import Combine
import Foundation

/// 社区页面持有的查询状态，依赖注入的 ForumService 管理分类、筛选与分页。
/// 请求代次阻止旧结果覆盖新查询；分类、筛选和页码更新保留现有重载行为。
@MainActor
final class ForumStore: ObservableObject {
    @Published private(set) var categories: [ForumCategory] = []
    @Published private(set) var posts: [ForumPost] = []
    @Published private(set) var total: Int64 = 0
    @Published private(set) var page = 0
    @Published private(set) var isLoadingCategories = false
    @Published private(set) var isLoadingPosts = false
    @Published private(set) var errorMessage: String?
    /// 最近一次发起的服务器检索词（仅 `source == .all` 时非空）；用于判断清空或取消时是否需要恢复原列表。
    @Published private(set) var activeServerQuery = ""
    @Published var selectedCategory = ""
    @Published var query = ""
    @Published var selectedTagID: Int64?

    var filterTags: [ForumTag] {
        guard source == .all, selectedCategory == "novel" else { return [] }
        return categories.first(where: { $0.slug == "novel" })?.tags
            .filter { ["书单", "工具", "教程", "资源"].contains($0.name) }
            .sorted { $0.sortOrder < $1.sortOrder } ?? []
    }
    @Published var sort: ForumSort = .active
    @Published private(set) var source: ForumFeedSource = .all

    // 同一次查询的翻页或刷新失败可保留原页，筛选条件改变后不能再展示原结果。
    private struct Feed: Equatable {
        let identity: AccountSessionIdentity?
        let source: ForumFeedSource
        let category: String
        let query: String
        let sort: ForumSort
        let tagID: Int64?
    }
    private var displayedFeed: Feed?
    private let pageSize = 20
    var pageCount: Int { max(1, Int((total + Int64(pageSize) - 1) / Int64(pageSize))) }
    var hasNextPage: Bool { Int64((page + 1) * pageSize) < total }
    private var categoryGeneration = RequestGeneration()
    private var requestGeneration = RequestGeneration()
    private let api: any ForumService

    private let session: any AccountSessionProviding

    init(api: any ForumService, session: any AccountSessionProviding) {
        self.session = session
        self.api = api
    }

    func selectCategory(_ slug: String) async {
        selectedTagID = nil
        selectedCategory = slug
        await loadPosts(page: 0)
    }

    func loadCategories() async {
        guard !isLoadingCategories else { return }
        let identity = session.sessionIdentity
        let generation = categoryGeneration.begin()
        isLoadingCategories = true
        defer { if categoryGeneration.isCurrent(generation) { isLoadingCategories = false } }
        do {
            let fetched = try await api.categories().sorted { categoryOrder($0.slug) < categoryOrder($1.slug) }
            guard categoryGeneration.isCurrent(generation), session.sessionIdentity == identity else { return }
            categories = fetched
            if !fetched.contains(where: { $0.slug == selectedCategory }) {
                selectedCategory = fetched.first?.slug ?? ""
            }
        } catch {
            guard categoryGeneration.isCurrent(generation), session.sessionIdentity == identity else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadPosts(page requestedPage: Int = 0) async {
        guard requestedPage >= 0 else { return }
        let generation = requestGeneration.begin()
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        activeServerQuery = source == .all ? normalizedQuery : ""
        let tagID = filterTags.contains(where: { $0.id == selectedTagID }) ? selectedTagID : nil
        let feed = Feed(identity: session.sessionIdentity, source: source, category: selectedCategory, query: activeServerQuery, sort: sort, tagID: tagID)
        if displayedFeed != feed { clearResults() }
        isLoadingPosts = true
        errorMessage = nil
        defer { if requestGeneration.isCurrent(generation) { isLoadingPosts = false } }
        do {
            let result = try await api.posts(
                page: requestedPage,
                pageSize: pageSize,
                category: selectedCategory,
                query: normalizedQuery,
                sort: sort,
                tagID: tagID,
                source: source
            )
            guard requestGeneration.isCurrent(generation), session.sessionIdentity == feed.identity else { return }
            displayedFeed = feed
            posts = result.items
            total = result.total
            page = requestedPage
        } catch {
            guard requestGeneration.isCurrent(generation), session.sessionIdentity == feed.identity else { return }
            errorMessage = error.localizedDescription
        }
    }

    func submitSearch() async {
        guard source == .all else { return }
        await loadPosts(page: 0)
    }

    @discardableResult
    func clearSearch() async -> Bool {
        let shouldReload = source == .all && !activeServerQuery.isEmpty
        query = ""
        guard shouldReload else { return false }
        await loadPosts(page: 0)
        return true
    }

    func refresh() async {
        let identity = session.sessionIdentity
        if categories.isEmpty { await loadCategories() }
        guard identity == session.sessionIdentity else { return }
        await loadPosts(page: 0)
    }

    func clearError() {
        errorMessage = nil
    }

    private func clearResults() {
        displayedFeed = nil
        posts = []
        total = 0
        page = 0
    }

    func accountDidChange() {
        categoryGeneration.invalidate()
        isLoadingCategories = false
        requestGeneration.invalidate()
        isLoadingPosts = false
        errorMessage = nil
        source = .all
        selectedTagID = nil
        query = ""
        activeServerQuery = ""
        clearResults()
    }

    func selectSource(_ value: ForumFeedSource) async {
        source = value
        selectedTagID = nil
        await loadPosts(page: 0)
    }

    private func categoryOrder(_ slug: String) -> Int {
        switch slug {
        case "announcements": 0
        case "novel": 1
        case "feedback": 2
        default: 3
        }
    }
}

/// 社区本地浏览记录状态，由 `LocalAppServices` 持有并共享注入，不建立全局单例。
/// 最多保留最近 200 篇浏览过的帖子，按最近访问时间倒序排列，仅存本机。
@MainActor
final class ForumBrowseHistoryStore: ObservableObject {
    @Published private(set) var items: [ForumBrowseHistoryItem]

    private let defaults: UserDefaults
    private let storageKey: String

    init(defaults: UserDefaults, storageKey: String = SettingsKey.communityBrowseHistory) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.items = ForumBrowseHistoryCodec.decode(defaults.data(forKey: storageKey))
    }

    func record(_ post: ForumPost, at date: Date = Date()) {
        items = ForumBrowseHistoryCodec.record(post, at: date, into: items)
        persist()
    }

    func remove(id: Int64) {
        let updated = ForumBrowseHistoryCodec.remove(id: id, from: items)
        guard updated.count != items.count else { return }
        items = updated
        persist()
    }

    func clear() {
        guard !items.isEmpty else { return }
        items = []
        defaults.removeObject(forKey: storageKey)
    }

    private func persist() {
        if let data = ForumBrowseHistoryCodec.encode(items) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

