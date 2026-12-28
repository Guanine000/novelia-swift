import Combine
import Foundation

/// Root 持有的远端文库查询与收藏状态，依赖文库和收藏服务，不管理本地文件。
/// 保留界面从 1 开始、API 从 0 开始的页码转换，以及过期搜索结果丢弃规则。
@MainActor
final class WenkuStore: ObservableObject {
    @Published private(set) var novels: [WenkuNovelOutline] = []
    @Published private(set) var favorites: [WenkuNovelOutline] = []
    @Published private(set) var folders: [NoveliaCloudFolder] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingFavorites = false
    @Published private(set) var isLoadingMoreFavorites = false
    @Published private(set) var canLoadMoreFavorites = false
    /// 当前页码，从 1 开始（API 从 0 开始）；与网页端一样按页浏览。
    @Published private(set) var page = 1
    @Published private(set) var pageCount = 1
    @Published private(set) var errorMessage: String?
    @Published private(set) var favoriteErrorMessage: String?

    private let api: any WenkuCatalogService
    private let favoritesAPI: any FavoritesService

    private let session: any AccountSessionProviding

    init(api: any WenkuCatalogService, favorites: any FavoritesService, session: any AccountSessionProviding) {
        self.session = session
        self.api = api
        self.favoritesAPI = favorites
    }
    private let pageSize = 24
    private var query = ""
    private var level = WenkuCatalogLevel.all
    private var querySession: AccountSessionIdentity?
    private var searchGeneration = RequestGeneration()
    private var favoriteGeneration = RequestGeneration()
    private var activeSession: AccountSessionIdentity?
    private var loadedFavoriteAccount: String?
    private var activeFavoriteFolderID: String?
    private var nextFavoritePage = 0
    private var inFlightFavoritesRefresh: (account: String, task: Task<Void, Never>)?
    /// 最近一次成功加载的查询；从详情页返回时 `.task` 会重新触发，命中则不清空列表，保留滚动位置。
    private var loadedQuery: String?
    private var loadedSession: AccountSessionIdentity?

    func hasLoaded(_ value: String, level: WenkuCatalogLevel = .all) -> Bool {
        self.level == level && loadedSession == session.sessionIdentity && loadedQuery == value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func search(_ value: String, level: WenkuCatalogLevel = .all) async {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != query || self.level != level || querySession != session.sessionIdentity { pageCount = 1 }
        self.level = level
        querySession = session.sessionIdentity
        query = trimmed
        await goTo(page: 1)
    }

    /// 翻到当前查询的指定页；出错后重试也走这里。
    func goTo(page target: Int) async {
        let identity = session.sessionIdentity
        // 切换账号时不让旧分页或重试把上一会话的分级带入新请求。
        guard identity == querySession else { return }
        let generation = searchGeneration.begin()
        loadedQuery = nil
        page = max(1, target)
        novels = []
        errorMessage = nil
        isLoading = true
        defer { if searchGeneration.isCurrent(generation) { isLoading = false } }

        do {
            let result = try await api.searchWenku(query: query, page: page - 1, pageSize: pageSize, level: level.rawValue)
            guard !Task.isCancelled, searchGeneration.isCurrent(generation), session.sessionIdentity == identity else { return }
            novels = result.novels
            pageCount = max(1, result.pageCount)
            loadedSession = identity
            loadedQuery = query
        } catch {
            guard !Task.isCancelled, searchGeneration.isCurrent(generation), session.sessionIdentity == identity else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// 启动或切换账号时仅清理旧账号状态，不自动发网络请求。
    func syncFavoriteAccount(_ account: String?) {
        let identity = account.flatMap { session.identity(for: $0) }
        guard activeSession != identity else { return }
        inFlightFavoritesRefresh?.task.cancel()
        inFlightFavoritesRefresh = nil
        favoriteGeneration.invalidate()
        activeSession = identity
        loadedFavoriteAccount = nil
        activeFavoriteFolderID = nil
        nextFavoritePage = 0
        canLoadMoreFavorites = false
        isLoadingFavorites = false
        isLoadingMoreFavorites = false
        folders = []
        favorites = []
        favoriteErrorMessage = nil
    }

    /// 文库收藏页按需加载：同账号已成功加载时直接复用。
    func refreshFavoritesIfNeeded(account: String?) async {
        guard let account, !account.isEmpty else {
            syncFavoriteAccount(nil)
            return
        }
        guard session.matchesAccount(account) else { return }
        syncFavoriteAccount(account)
        if loadedFavoriteAccount == account, favoriteErrorMessage == nil {
            return
        }
        await refreshFavorites(account: account)
    }

    func refreshFavorites(account: String?) async {
        guard let account, !account.isEmpty else {
            syncFavoriteAccount(nil)
            return
        }
        guard let identity = session.identity(for: account) else { return }
        syncFavoriteAccount(account)
        // 同账号已有刷新在途时复用同一个任务，避免重复翻页请求。
        if let existing = inFlightFavoritesRefresh, existing.account == account {
            await existing.task.value
            return
        }
        inFlightFavoritesRefresh?.task.cancel()
        let generation = favoriteGeneration.begin()
        favoriteErrorMessage = nil
        isLoadingFavorites = true
        isLoadingMoreFavorites = false

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.favoriteGeneration.isCurrent(generation) {
                    self.isLoadingFavorites = false
                    if self.inFlightFavoritesRefresh?.account == account {
                        self.inFlightFavoritesRefresh = nil
                    }
                }
            }
            do {
                guard self.session.matchesSession(identity) else { return }
                let availableFolders = try await self.favoritesAPI.cloudWenkuFavoriteFolders()
                try Task.checkCancellation()
                guard self.session.matchesSession(identity) else { return }
                let targetFolderID = availableFolders.count > 1 ? "all" : availableFolders.first?.id
                let batch: [WenkuNovelOutline]
                if let targetFolderID {
                    batch = try await self.favoritesAPI.cloudWenkuFavorites(folderId: targetFolderID, page: 0, pageSize: self.pageSize).novels
                } else {
                    batch = []
                }
                try Task.checkCancellation()
                guard self.favoriteGeneration.isCurrent(generation), self.session.matchesSession(identity) else { return }
                self.folders = availableFolders
                self.activeFavoriteFolderID = targetFolderID
                var seen = Set<String>()
                self.favorites = batch.filter { seen.insert($0.id).inserted }
                self.nextFavoritePage = 1
                self.canLoadMoreFavorites = targetFolderID != nil && batch.count >= self.pageSize
                self.loadedFavoriteAccount = account
            } catch is CancellationError {
                return
            } catch {
                guard self.favoriteGeneration.isCurrent(generation), self.session.matchesSession(identity) else { return }
                self.favoriteErrorMessage = error.localizedDescription
            }
        }
        inFlightFavoritesRefresh = (account, task)
        await task.value
    }

    func loadMoreFavorites(account: String?) async {
        guard let account, let identity = session.identity(for: account), activeSession == identity,
              let folderID = activeFavoriteFolderID,
              canLoadMoreFavorites, !isLoadingFavorites, !isLoadingMoreFavorites else { return }
        let generation = favoriteGeneration.begin()
        let page = nextFavoritePage
        isLoadingMoreFavorites = true
        favoriteErrorMessage = nil
        defer {
            if favoriteGeneration.isCurrent(generation) { isLoadingMoreFavorites = false }
        }
        do {
            let result = try await favoritesAPI.cloudWenkuFavorites(folderId: folderID, page: page, pageSize: pageSize)
            guard favoriteGeneration.isCurrent(generation), session.matchesSession(identity) else { return }
            var seen = Set(favorites.map(\.id))
            let appended = result.novels.filter { seen.insert($0.id).inserted }
            favorites.append(contentsOf: appended)
            nextFavoritePage = page + 1
            canLoadMoreFavorites = result.novels.count >= pageSize
        } catch {
            guard favoriteGeneration.isCurrent(generation), session.matchesSession(identity) else { return }
            favoriteErrorMessage = error.localizedDescription
        }
    }

    private func prepareEdit(_ account: String?) throws -> AccountSessionIdentity {
        guard let account, let identity = session.identity(for: account) else { throw CancellationError() }
        syncFavoriteAccount(account)
        return identity
    }

    func toggleFavorite(_ novel: WenkuNovelOutline, account: String) async throws {
        let identity = try prepareEdit(account)
        if novel.favored != nil || favorites.contains(where: { $0.id == novel.id }) {
            guard let folderID = novel.favored ?? favorites.first(where: { $0.id == novel.id })?.favored else {
                throw WenkuStoreError.favoriteFolderUnavailable
            }
            try await favoritesAPI.removeCloudWenkuFavorite(novelId: novel.id, folderId: folderID)
            guard session.matchesSession(identity) else { throw CancellationError() }
            favorites.removeAll { $0.id == novel.id }
        } else {
            if folders.isEmpty {
                let loaded = try await favoritesAPI.cloudWenkuFavoriteFolders()
                guard session.matchesSession(identity) else { throw CancellationError() }
                folders = loaded
            }
            guard let folder = folders.first else { throw WenkuStoreError.noFavoriteFolder }
            try await favoritesAPI.addCloudWenkuFavorite(novelId: novel.id, folderId: folder.id)
            guard session.matchesSession(identity) else { throw CancellationError() }
            favorites.insert(
                WenkuNovelOutline(id: novel.id, title: novel.title, titleZh: novel.titleZh, cover: novel.cover, favored: folder.id),
                at: 0
            )
        }
        novels = novels.map { item in
            guard item.id == novel.id else { return item }
            let folder = favorites.first(where: { $0.id == item.id })?.favored
            return WenkuNovelOutline(id: item.id, title: item.title, titleZh: item.titleZh, cover: item.cover, favored: folder)
        }
    }

    func createFolder(title: String) async throws {
        let identity = try prepareEdit(session.username)
        guard folders.count < 20 else { throw WenkuStoreError.folderLimit }
        let id = try await favoritesAPI.createCloudWenkuFavoriteFolder(title: title)
        guard session.matchesSession(identity) else { throw CancellationError() }
        folders.append(NoveliaCloudFolder(id: id, title: title.trimmingCharacters(in: .whitespacesAndNewlines)))
        favoriteErrorMessage = nil
    }

    func renameFolder(id: String, title: String) async throws {
        let identity = try prepareEdit(session.username)
        try await favoritesAPI.renameCloudWenkuFavoriteFolder(id: id, title: title)
        guard session.matchesSession(identity) else { throw CancellationError() }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        folders = folders.map { $0.id == id ? NoveliaCloudFolder(id: id, title: trimmed) : $0 }
        favoriteErrorMessage = nil
    }

    func deleteFolder(id: String, account: String?) async throws {
        let identity = try prepareEdit(account)
        try await favoritesAPI.deleteCloudWenkuFavoriteFolder(id: id)
        guard session.matchesSession(identity) else { throw CancellationError() }
        folders.removeAll { $0.id == id }
        await refreshFavorites(account: account)
    }
}

private enum WenkuStoreError: LocalizedError {
    case favoriteFolderUnavailable
    case noFavoriteFolder
    case folderLimit

    var errorDescription: String? {
        switch self {
        case .favoriteFolderUnavailable: "找不到这本文库小说所在的收藏夹，请刷新后重试。"
        case .noFavoriteFolder: "账号没有可用的文库收藏夹。"
        case .folderLimit: "收藏夹最多只能创建20个。"
        }
    }
}

