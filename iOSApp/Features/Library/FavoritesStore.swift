import Combine
import Foundation

/// Root 持有的云端收藏状态，依赖收藏服务、账号接口和偏好存储。
/// 保留账号隔离与请求代次检查，不能让退出或切换账号后的旧请求覆盖当前列表。
@MainActor
final class FavoritesStore: ObservableObject {
    @Published private(set) var novels: [Novel] = []
    @Published private(set) var folders: [NoveliaCloudFolder] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var canLoadMore = false
    @Published private(set) var errorMessage: String?

    private let api: any FavoritesService
    private let session: any AccountSessionProviding
    private let defaults: UserDefaults
    private var activeSession: AccountSessionIdentity?
    private var loadedAccount: String?
    private var activeFolderID: String?
    private var nextPage = 0
    private var refreshGeneration = RequestGeneration()
    private var inFlightRefresh: (account: String, task: Task<Void, Never>)?
    /// 刷新进行中完成的增删（含详情页带回的状态），按发生顺序记录；刷新结果写入前重新套用，
    /// 避免刷新开始前取得的旧列表盖过之后的操作。值为 nil 表示移除。
    private var editsDuringRefresh: [(id: String, saved: Novel?)] = []

    init(api: any FavoritesService, session: any AccountSessionProviding, defaults: UserDefaults = .standard) {
        self.api = api
        self.session = session
        self.defaults = defaults
    }

    func contains(_ novel: Novel) -> Bool {
        novels.contains { $0.id == novel.id }
    }

    func report(_ error: Error) {
        errorMessage = error.localizedDescription
    }

    func folderID(for novel: Novel) -> String? {
        novels.first { $0.id == novel.id }?.cloudFavoriteFolderID ?? novel.cloudFavoriteFolderID
    }

    /// 启动或切换账号时仅同步本地缓存与账号隔离状态，不自动发网络请求。
    func syncAccount(_ account: String?) {
        let identity = account.flatMap { session.identity(for: $0) }
        guard activeSession != identity else { return }
        inFlightRefresh?.task.cancel()
        inFlightRefresh = nil
        refreshGeneration.invalidate()
        activeSession = identity
        loadedAccount = nil
        activeFolderID = nil
        nextPage = 0
        canLoadMore = false
        isLoading = false
        isLoadingMore = false
        errorMessage = nil
        editsDuringRefresh = []
        guard let account = identity?.account else {
            novels = []
            folders = []
            return
        }
        novels = cachedNovels(for: account)
        folders = cachedFolders(for: account)
    }

    /// 收藏页按需加载：同账号已成功加载时直接复用当前结果，避免重复全量请求。
    func refreshIfNeeded(account: String?) async {
        guard let account, !account.isEmpty else {
            syncAccount(nil)
            return
        }
        guard session.identity(for: account) != nil else { await refresh(account: account); return }
        syncAccount(account)
        if loadedAccount == account, errorMessage == nil {
            return
        }
        await refresh(account: account)
    }

    func refresh(account: String?) async {
        guard let account, !account.isEmpty else {
            syncAccount(nil)
            return
        }
        guard let identity = session.identity(for: account) else {
            if session.sessionIdentity == nil { syncAccount(nil) }
            errorMessage = NoveliaFavoritesError.loginRequired.localizedDescription
            return
        }
        syncAccount(account)
        if let existing = inFlightRefresh, existing.account == account {
            await existing.task.value
            return
        }

        inFlightRefresh?.task.cancel()
        let generation = refreshGeneration.begin()
        errorMessage = nil
        if novels.isEmpty || loadedAccount != account {
            novels = cachedNovels(for: account)
        }
        editsDuringRefresh = []
        isLoading = true
        isLoadingMore = false

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.refreshGeneration.isCurrent(generation) {
                    self.isLoading = false
                    if self.inFlightRefresh?.account == account {
                        self.inFlightRefresh = nil
                    }
                }
            }
            do {
                guard self.session.matchesSession(identity) else { return }
                let api = try self.service(for: account)
                let folders = try await api.cloudFavoriteFolders()
                try Task.checkCancellation()
                // Android 客户端仅在有多个文件夹时开放聚合的“all”路由；
                // 只有一个文件夹的账户使用该文件夹的实际 ID。
                guard self.session.matchesSession(identity) else { return }
                let targetFolderID = folders.count > 1 ? "all" : folders.first?.id
                let batch: [Novel]
                if let targetFolderID {
                    batch = try await api.cloudFavorites(folderId: targetFolderID, page: 0)
                } else {
                    batch = []
                }
                try Task.checkCancellation()
                guard self.refreshGeneration.isCurrent(generation), self.session.matchesSession(identity) else { return }
                var refreshed = self.deduplicated(batch)
                for edit in self.editsDuringRefresh {
                    refreshed.removeAll { $0.id == edit.id }
                    if let saved = edit.saved { refreshed.insert(saved, at: 0) }
                }
                self.editsDuringRefresh = []
                self.folders = folders
                self.activeFolderID = targetFolderID
                self.novels = refreshed
                self.nextPage = 1
                self.canLoadMore = targetFolderID != nil && batch.count >= 20
                self.loadedAccount = account
                self.saveCache(self.novels, for: account)
                self.saveFoldersCache(self.folders, for: account)
            } catch is CancellationError {
                return
            } catch {
                guard self.refreshGeneration.isCurrent(generation), self.session.matchesSession(identity) else { return }
                self.errorMessage = error.localizedDescription
            }
        }
        inFlightRefresh = (account, task)
        await task.value
    }

    func loadMore(account: String?) async {
        guard let account, let identity = session.identity(for: account), activeSession == identity,
              let folderID = activeFolderID,
              canLoadMore, !isLoading, !isLoadingMore else { return }
        let generation = refreshGeneration.begin()
        let page = nextPage
        isLoadingMore = true
        errorMessage = nil
        defer {
            if refreshGeneration.isCurrent(generation) { isLoadingMore = false }
        }
        do {
            let api = try service(for: account)
            let batch = try await api.cloudFavorites(folderId: folderID, page: page)
            guard refreshGeneration.isCurrent(generation), session.matchesSession(identity) else { return }
            novels = deduplicated(novels + batch)
            nextPage = page + 1
            canLoadMore = batch.count >= 20
            saveCache(novels, for: account)
        } catch {
            guard refreshGeneration.isCurrent(generation), session.matchesSession(identity) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func prepareEdit(_ account: String) throws -> AccountSessionIdentity {
        guard let identity = session.identity(for: account) else { throw NoveliaFavoritesError.loginRequired }
        syncAccount(account)
        return identity
    }

    func folders(account: String) async throws -> [NoveliaCloudFolder] {
        let identity = try prepareEdit(account)
        let loaded = try await service(for: account).cloudFavoriteFolders()
        guard session.matchesSession(identity) else { throw CancellationError() }
        folders = loaded
        saveFoldersCache(loaded, for: account)
        return loaded
    }

    func createFolder(title: String, account: String) async throws {
        let identity = try prepareEdit(account)
        guard folders.count < 20 else { throw NoveliaFavoritesError.folderLimit }
        let id = try await service(for: account).createCloudFavoriteFolder(title: title)
        guard session.matchesSession(identity) else { return }
        folders.append(NoveliaCloudFolder(id: id, title: title.trimmingCharacters(in: .whitespacesAndNewlines)))
        saveFoldersCache(folders, for: account)
        errorMessage = nil
    }

    func renameFolder(id: String, title: String, account: String) async throws {
        let identity = try prepareEdit(account)
        try await service(for: account).renameCloudFavoriteFolder(id: id, title: title)
        guard session.matchesSession(identity) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        folders = folders.map { $0.id == id ? NoveliaCloudFolder(id: id, title: trimmed) : $0 }
        saveFoldersCache(folders, for: account)
        errorMessage = nil
    }

    func deleteFolder(id: String, account: String) async throws {
        let identity = try prepareEdit(account)
        try await service(for: account).deleteCloudFavoriteFolder(id: id)
        guard session.matchesSession(identity) else { return }
        folders.removeAll { $0.id == id }
        saveFoldersCache(folders, for: account)
        await refresh(account: account)
    }

    func add(_ novel: Novel, to folder: NoveliaCloudFolder, account: String) async throws {
        let identity = try prepareEdit(account)
        guard let providerId = novel.providerId, let novelId = novel.novelId else {
            throw NoveliaFavoritesError.unsupportedNovel
        }
        let api = try service(for: account)
        try await api.addCloudFavorite(providerId: providerId, novelId: novelId, folderId: folder.id)
        guard session.matchesSession(identity) else { return }
        let saved = compact(novel, folderID: folder.id)
        novels.removeAll { $0.id == saved.id }
        novels.insert(saved, at: 0)
        recordEdit(id: saved.id, saved: saved)
        saveCache(novels, for: account)
        errorMessage = nil
    }

    func remove(_ novel: Novel, account: String) async throws {
        let identity = try prepareEdit(account)
        guard let providerId = novel.providerId,
              let novelId = novel.novelId,
              let folderID = folderID(for: novel) else {
            throw NoveliaFavoritesError.favoriteFolderUnavailable
        }
        let api = try service(for: account)
        try await api.removeCloudFavorite(providerId: providerId, novelId: novelId, folderId: folderID)
        guard session.matchesSession(identity) else { return }
        novels.removeAll { $0.id == novel.id }
        recordEdit(id: novel.id, saved: nil)
        saveCache(novels, for: account)
        errorMessage = nil
    }

    private func recordEdit(id: String, saved: Novel?) {
        if isLoading { editsDuringRefresh.append((id, saved)) }
    }

    /// 应用已登录小说详情返回的账户专属收藏状态。
    func updateStatus(from novel: Novel, account: String?) {
        guard let account, let identity = session.identity(for: account), activeSession == identity else { return }
        guard let folderID = novel.cloudFavoriteFolderID else {
            novels.removeAll { $0.id == novel.id }
            recordEdit(id: novel.id, saved: nil)
            saveCache(novels, for: account)
            return
        }
        let saved = compact(novel, folderID: folderID)
        novels.removeAll { $0.id == novel.id }
        novels.insert(saved, at: 0)
        recordEdit(id: saved.id, saved: saved)
        saveCache(novels, for: account)
    }

    private func service(for account: String) throws -> any FavoritesService {
        guard session.matchesAccount(account) else {
            throw NoveliaFavoritesError.loginRequired
        }
        return api
    }

    private func cacheKey(for account: String) -> String {
        "cloudFavorites.v1.\(account)"
    }

    private func foldersCacheKey(for account: String) -> String {
        "cloudFavoriteFolders.v1.\(account)"
    }

    private func cachedNovels(for account: String) -> [Novel] {
        guard let data = defaults.data(forKey: cacheKey(for: account)),
              let saved = try? JSONDecoder().decode([Novel].self, from: data) else { return [] }
        return saved
    }

    private func cachedFolders(for account: String) -> [NoveliaCloudFolder] {
        guard let data = defaults.data(forKey: foldersCacheKey(for: account)),
              let saved = try? JSONDecoder().decode([NoveliaCloudFolder].self, from: data) else { return [] }
        return saved
    }

    private func saveCache(_ novels: [Novel], for account: String) {
        guard let data = try? JSONEncoder().encode(novels.map {
            compact($0, folderID: $0.cloudFavoriteFolderID ?? "")
        }) else { return }
        defaults.set(data, forKey: cacheKey(for: account))
    }

    private func saveFoldersCache(_ folders: [NoveliaCloudFolder], for account: String) {
        guard let data = try? JSONEncoder().encode(folders) else { return }
        defaults.set(data, forKey: foldersCacheKey(for: account))
    }

    private func compact(_ novel: Novel, folderID: String) -> Novel {
        Novel(
            id: novel.id,
            title: novel.title,
            author: novel.author,
            originalTitle: novel.originalTitle,
            summary: novel.summary,
            genres: novel.genres,
            chapters: novel.chapters.map {
                NovelChapter(id: $0.id, title: $0.title, originalText: "", translatedText: "")
            },
            accent: novel.accent,
            providerId: novel.providerId,
            novelId: novel.novelId,
            wenkuId: novel.wenkuId,
            cloudFavoriteFolderID: folderID.isEmpty ? nil : folderID,
            translationChapterCounts: novel.translationChapterCounts,
            totalCharacters: novel.totalCharacters,
            publicationType: novel.publicationType
        )
    }

    private func deduplicated(_ novels: [Novel]) -> [Novel] {
        var seen = Set<String>()
        return novels.filter { seen.insert($0.id).inserted }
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

private enum NoveliaFavoritesError: LocalizedError {
    case loginRequired
    case unsupportedNovel
    case favoriteFolderUnavailable
    case folderLimit

    var errorDescription: String? {
        switch self {
        case .loginRequired: "请先登录 Novelia 账号，再同步网页收藏。"
        case .unsupportedNovel: "该作品不支持加入 Novelia 网页收藏。"
        case .favoriteFolderUnavailable: "缺少云端收藏夹信息，请刷新网页收藏后重试。"
        case .folderLimit: "收藏夹最多只能创建20个。"
        }
    }
}
