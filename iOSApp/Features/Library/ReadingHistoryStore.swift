import Combine
import Foundation

/// Root 持有的云端历史/续读状态，依赖历史服务与账号接口；本地阅读位置另行保存。
/// 分页与续读结果必须匹配当前账号和请求代次，保留退出后的清理行为。
@MainActor
final class ReadingHistoryStore: ObservableObject {
    @Published private(set) var items: [NoveliaCloudReadingHistoryItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var canLoadMore = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var isPaused = false

    private let api: any ReadingHistoryService
    private let session: any AccountSessionProviding
    private let defaults: UserDefaults
    private var activeAccount: String?
    private var refreshGeneration = 0
    private var nextPage = 0
    private var accountGeneration = 0
    // 暂停只阻止上报，清空和删除还会使列表读取失效。两者不能共用一次刷新代次。
    private var recordGeneration = 0
    private var pauseGeneration = 0
    private var pauseKnown = false
    private var changingPause = false

    init(api: any ReadingHistoryService, session: any AccountSessionProviding, defaults: UserDefaults = .standard) {
        self.api = api
        self.session = session
        self.defaults = defaults
    }

    // 切换账号时也可能没有打开历史页。会话代次区分退出后重新登录的同名账号。
    func syncAccount(_ account: String?) {
        guard activeAccount != account else { return }
        activeAccount = account
        accountGeneration += 1
        recordGeneration += 1
        pauseGeneration += 1
        pauseKnown = false
        changingPause = false
        isPaused = false
        invalidateReads()
        items = account.map { cachedItems(for: $0) } ?? []
        canLoadMore = false
        nextPage = 0
    }

    private func invalidateReads() {
        refreshGeneration += 1
        isLoading = false
        isLoadingMore = false
        errorMessage = nil
    }

    private func isCurrent(_ account: String, _ generation: Int) -> Bool {
        accountGeneration == generation && activeAccount == account && session.matchesAccount(account)
    }

    func refresh(account: String?) async {
        guard let account, !account.isEmpty else { syncAccount(nil); return }
        guard session.matchesAccount(account) else { return }
        syncAccount(account)
        invalidateReads()
        let generation = refreshGeneration
        let pauseVersion = pauseGeneration
        let mayUpdatePause = !changingPause
        isLoading = true
        defer {
            if generation == refreshGeneration { isLoading = false }
        }

        do {
            let api = try service(for: account)
            async let fetchedItems = api.cloudReadingHistory(page: 0)
            async let paused: Bool? = try? await api.readingHistoryPaused()
            let fetched = try await fetchedItems
            let historyPaused = await paused
            guard generation == refreshGeneration, activeAccount == account, session.matchesAccount(account) else { return }
            if mayUpdatePause, pauseVersion == pauseGeneration {
                if let historyPaused { applyPause(historyPaused) }
                else { pauseKnown = false }
            }
            items = deduplicated(fetched)
            nextPage = 1
            canLoadMore = fetched.count == 20
            saveCache(items, for: account)
        } catch {
            guard generation == refreshGeneration, activeAccount == account, session.matchesAccount(account) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadMore(account: String?, retry: Bool = false) async {
        guard let account, account == activeAccount, canLoadMore, !isLoading, !isLoadingMore else { return }
        guard errorMessage == nil || retry else { return }
        let generation = refreshGeneration
        let page = nextPage
        isLoadingMore = true
        errorMessage = nil
        defer {
            if generation == refreshGeneration { isLoadingMore = false }
        }

        do {
            let fetched = try await service(for: account).cloudReadingHistory(page: page)
            guard generation == refreshGeneration, activeAccount == account, session.matchesAccount(account) else { return }
            isLoadingMore = false
            items = deduplicated(items + fetched)
            nextPage += 1
            canLoadMore = fetched.count == 20
            saveCache(items, for: account)
        } catch {
            guard generation == refreshGeneration, activeAccount == account, session.matchesAccount(account) else { return }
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
        guard !changingPause else { return }
        changingPause = true
        pauseGeneration += 1
        let version = pauseGeneration
        defer { if version == pauseGeneration { changingPause = false } }
        try await api.setReadingHistoryPaused(paused)
        guard version == pauseGeneration, session.matchesAccount(account) else { return }
        applyPause(paused)
        errorMessage = nil
    }

    func clear(account: String) async throws {
        let api = try service(for: account)
        syncAccount(account)
        let generation = accountGeneration
        try await api.clearReadingHistory()
        guard isCurrent(account, generation) else { return }
        invalidateReads()
        recordGeneration += 1
        items = []
        canLoadMore = false
        nextPage = 0
        saveCache([], for: account)
    }

    func delete(_ item: NoveliaCloudReadingHistoryItem, account: String) async throws {
        guard let providerId = item.novel.providerId, let novelId = item.novel.novelId else {
            throw NoveliaReadingHistoryError.unsupportedNovel
        }
        let api = try service(for: account)
        syncAccount(account)
        let generation = accountGeneration
        try await api.deleteReadingHistory(providerId: providerId, novelId: novelId)
        guard isCurrent(account, generation) else { return }
        invalidateReads()
        recordGeneration += 1
        items.removeAll { $0.id == item.id }
        saveCache(items, for: account)
    }

    func recordRead(novel: Novel, chapterId: String, account: String?) async {
        guard let account, !account.isEmpty,
              let providerId = novel.providerId, let novelId = novel.novelId,
              !chapterId.isEmpty else { return }

        guard session.matchesAccount(account) else { return }
        syncAccount(account)
        guard !changingPause, !pauseKnown || !isPaused else { return }
        let generation = recordGeneration
        let version = pauseGeneration
        do {
            // 直接进入阅读器时可能还没拉取过历史。未确认允许记录时不发送章节，也不排队补发。
            if !pauseKnown {
                let paused = try await api.readingHistoryPaused()
                guard generation == recordGeneration, version == pauseGeneration,
                      session.matchesAccount(account), !changingPause else { return }
                if !pauseKnown { applyPause(paused) }
            }
            guard !isPaused, !Task.isCancelled else { return }
            try await service(for: account).updateWebReadingHistory(
                providerId: providerId,
                novelId: novelId,
                chapterId: chapterId
            )
            guard generation == recordGeneration, session.matchesAccount(account), !isPaused else { return }
            invalidateReads()
            let item = NoveliaCloudReadingHistoryItem(
                novel: novel,
                lastReadAt: Int64(Date().timeIntervalSince1970)
            )
            items = deduplicated([item] + items)
            saveCache(items, for: account)
        } catch {
            guard generation == recordGeneration, session.matchesAccount(account) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func continuation(for item: NoveliaCloudReadingHistoryItem, account: String) async throws -> CloudReadingContinuation {
        guard let providerId = item.novel.providerId, let novelId = item.novel.novelId else {
            throw NoveliaReadingHistoryError.unsupportedNovel
        }
        let detail = try await service(for: account).novelForContinuation(providerId: providerId, novelId: novelId)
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

    private func cacheKey(for account: String) -> String { "cloudReadingHistory.v1.\(account)" }

    private func cachedItems(for account: String) -> [NoveliaCloudReadingHistoryItem] {
        guard let data = defaults.data(forKey: cacheKey(for: account)),
              let saved = try? JSONDecoder().decode([NoveliaCloudReadingHistoryItem].self, from: data) else { return [] }
        return saved
    }

    private func saveCache(_ items: [NoveliaCloudReadingHistoryItem], for account: String) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: cacheKey(for: account))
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
