import Combine
import Foundation

/// 发现页面持有的查询状态，依赖目录/文库服务；请求编码由具体 API 适配负责。
/// 保留页码转换、过期结果丢弃及成功查询复用，避免详情返回时清空列表和位置。
@MainActor
final class DiscoverStore: ObservableObject {
    @Published private(set) var novels: [Novel] = []
    @Published private(set) var wenkuNovels: [WenkuNovelOutline] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    /// 当前页码，从 1 开始；与网页端一样按页浏览。
    @Published private(set) var page = 1
    @Published private(set) var pageCount = 1

    private let api: any NovelCatalogService
    private let wenku: any WenkuCatalogService

    init(api: any NovelCatalogService, wenku: any WenkuCatalogService) {
        self.api = api
        self.wenku = wenku
    }
    private var activeQuery: String?
    private var activeExactTag = false
    private var activeFilter = NovelCatalogFilter.standard
    private var requests = RequestGeneration()
    /// 最近一次成功加载的查询；从详情页返回时 `.task` 会重新触发，命中则不清空列表，保留滚动位置。
    private var loadedKey: String?

    /// 供 `.task` 调用：同一查询与筛选已经成功加载过时直接返回，否则从第 1 页开始搜索。
    func searchIfNeeded(query: String, exactTag: Bool = false,
                        filter: NovelCatalogFilter = .standard) async {
        guard loadedKey != Self.key(query, exactTag, filter) else { return }
        await search(query: query, exactTag: exactTag, filter: filter)
    }

    func search(query: String, exactTag: Bool = false,
                filter: NovelCatalogFilter = .standard) async {
        await load(query: query, exactTag: exactTag, page: 1, filter: filter)
    }

    /// 翻到当前查询的指定页；出错后重试也走这里。
    func goTo(page target: Int) async {
        await load(query: activeQuery ?? "", exactTag: activeExactTag, page: target, filter: activeFilter)
    }

    private static func key(_ query: String, _ exactTag: Bool, _ filter: NovelCatalogFilter) -> String {
        "\(exactTag ? 1 : 0)|\(filter.kind.rawValue)|\(filter.rating.rawValue)|\(filter.sort.rawValue)|\(query)"
    }

    private func load(query: String, exactTag: Bool, page target: Int,
                      filter: NovelCatalogFilter) async {
        let generation = requests.begin()
        // 只有输入搜索词时防抖；翻页和切换筛选立即请求。
        let debounce = query != activeQuery || exactTag != activeExactTag
        loadedKey = nil
        activeQuery = query
        activeExactTag = exactTag
        activeFilter = filter
        page = max(1, target)
        if debounce { pageCount = 1 }
        novels = []
        wenkuNovels = []
        isLoading = true
        errorMessage = nil
        defer {
            if requests.isCurrent(generation) { isLoading = false }
        }

        do {
            if debounce {
                try await Task.sleep(nanoseconds: 350_000_000)
                try Task.checkCancellation()
            }
            guard requests.isCurrent(generation) else { return }
            let result = try await api.searchNovels(query: query, page: page, exactTag: exactTag, filter: filter)
            try Task.checkCancellation()
            guard requests.isCurrent(generation) else { return }
            novels = result.novels
            pageCount = max(1, result.pageCount)
            if page == 1, result.novels.isEmpty,
               !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // 网络小说书源只按片段匹配标题/关键词，整本书名或中文译名常常搜不到；
                // 此时再查一次文库（中文译本）作为兜底，用户可以从文库详情页跳回网络小说。
                let wenkuPage = try? await wenku.searchWenku(query: query, page: 0, pageSize: 12, level: 0)
                try Task.checkCancellation()
                guard requests.isCurrent(generation) else { return }
                wenkuNovels = wenkuPage?.novels ?? []
            }
            // 文库补查也是首次加载的一部分。中途取消后，返回页面仍需重新查询。
            loadedKey = Self.key(query, exactTag, filter)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, requests.isCurrent(generation) else { return }
            novels = []
            errorMessage = error.localizedDescription
        }
    }
}

@MainActor
final class RankingStore: ObservableObject {
    @Published private(set) var novels: [Novel] = []
    @Published private(set) var pageCount = 1
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private let api: any NovelCatalogService

    init(api: any NovelCatalogService) { self.api = api }
    private var requests = RequestGeneration()
    private var loadedPage: Int?

    /// 供 `.task` 调用：从详情页返回时不重新加载已显示的同一页。
    func loadIfNeeded(page: Int) async {
        guard loadedPage != page else { return }
        await load(page: page)
    }

    func load(page: Int) async {
        let generation = requests.begin()
        loadedPage = nil
        isLoading = true
        errorMessage = nil
        novels = []
        defer {
            if requests.isCurrent(generation) { isLoading = false }
        }

        do {
            let result = try await api.siteRankedNovels(page: page)
            try Task.checkCancellation()
            guard requests.isCurrent(generation) else { return }
            novels = result.novels
            pageCount = result.pageCount
            loadedPage = page
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, requests.isCurrent(generation) else { return }
            errorMessage = error.localizedDescription
        }
    }
}
