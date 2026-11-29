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
    private var activeAccount: String?
    private var loadedAccount: String?
    private var activeFolderID: String?
    private var nextPage = 0
    private var refreshGeneration = 0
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
        guard activeAccount != account else { return }
        inFlightRefresh?.task.cancel()
        inFlightRefresh = nil
        refreshGeneration += 1
        activeAccount = account
        loadedAccount = nil
        activeFolderID = nil
        nextPage = 0
        canLoadMore = false
        isLoading = false
        isLoadingMore = false
        errorMessage = nil
        editsDuringRefresh = []
        guard let account, !account.isEmpty else {
            novels = []
            folders = []
            return
        }
        novels = cachedNovels(for: account)
        folders = []
    }

    /// 收藏页按需加载：同账号已成功加载时直接复用当前结果，避免重复全量请求。
    func refreshIfNeeded(account: String?) async {
        guard let account, !account.isEmpty else {
            syncAccount(nil)
            return
        }
        if loadedAccount == account, errorMessage == nil {
            return
        }
        await refresh(account: account)
    }

    func refresh(account: String?) async {
        guard let account, !account.isEmpty else {
            inFlightRefresh?.task.cancel()
            inFlightRefresh = nil
            refreshGeneration += 1
            activeAccount = account
            loadedAccount = nil
            activeFolderID = nil
            nextPage = 0
            novels = []
            folders = []
            canLoadMore = false
            isLoading = false
            isLoadingMore = false
            errorMessage = nil
            return
        }

        // 同账号已有刷新在途时复用同一个任务，避免启动与页面同时翻页造成重复请求。
        if let existing = inFlightRefresh, existing.account == account {
            await existing.task.value
            return
        }

        inFlightRefresh?.task.cancel()
        refreshGeneration += 1
        let generation = refreshGeneration
        activeAccount = account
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
                if self.refreshGeneration == generation {
                    self.isLoading = false
                    if self.inFlightRefresh?.account == account {
                        self.inFlightRefresh = nil
                    }
                }
            }
            do {
                let api = try self.service(for: account)
                let folders = try await api.cloudFavoriteFolders()
                try Task.checkCancellation()
                // Android 客户端仅在有多个文件夹时开放聚合的“all”路由；
                // 只有一个文件夹的账户使用该文件夹的实际 ID。
                let targetFolderID = folders.count > 1 ? "all" : folders.first?.id
                let batch: [Novel]
                if let targetFolderID {
                    batch = try await api.cloudFavorites(folderId: targetFolderID, page: 0)
                } else {
                    batch = []
                }
                try Task.checkCancellation()
                guard generation == self.refreshGeneration, self.activeAccount == account else { return }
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
            } catch is CancellationError {
                return
            } catch {
                guard generation == self.refreshGeneration, self.activeAccount == account else { return }
                self.errorMessage = error.localizedDescription
            }
        }
        inFlightRefresh = (account, task)
        await task.value
    }

    func loadMore(account: String?) async {
        guard let account, account == activeAccount,
              let folderID = activeFolderID,
              canLoadMore, !isLoading, !isLoadingMore else { return }
        let generation = refreshGeneration
        let page = nextPage
        isLoadingMore = true
        errorMessage = nil
        defer {
            if generation == refreshGeneration { isLoadingMore = false }
        }
        do {
            let api = try service(for: account)
            let batch = try await api.cloudFavorites(folderId: folderID, page: page)
            guard generation == refreshGeneration, activeAccount == account else { return }
            novels = deduplicated(novels + batch)
            nextPage = page + 1
            canLoadMore = batch.count >= 20
            saveCache(novels, for: account)
        } catch {
            guard generation == refreshGeneration, activeAccount == account else { return }
            errorMessage = error.localizedDescription
        }
    }

    func folders(account: String) async throws -> [NoveliaCloudFolder] {
        let loaded = try await service(for: account).cloudFavoriteFolders()
        if activeAccount == account { folders = loaded }
        return loaded
    }

    func createFolder(title: String, account: String) async throws {
        guard folders.count < 20 else { throw NoveliaFavoritesError.folderLimit }
        let id = try await service(for: account).createCloudFavoriteFolder(title: title)
        guard activeAccount == account else { return }
        folders.append(NoveliaCloudFolder(id: id, title: title.trimmingCharacters(in: .whitespacesAndNewlines)))
        errorMessage = nil
    }

    func renameFolder(id: String, title: String, account: String) async throws {
        try await service(for: account).renameCloudFavoriteFolder(id: id, title: title)
        guard activeAccount == account else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        folders = folders.map { $0.id == id ? NoveliaCloudFolder(id: id, title: trimmed) : $0 }
        errorMessage = nil
    }

    func deleteFolder(id: String, account: String) async throws {
        try await service(for: account).deleteCloudFavoriteFolder(id: id)
        guard activeAccount == account else { return }
        folders.removeAll { $0.id == id }
        await refresh(account: account)
    }

    func add(_ novel: Novel, to folder: NoveliaCloudFolder, account: String) async throws {
        guard let providerId = novel.providerId, let novelId = novel.novelId else {
            throw NoveliaFavoritesError.unsupportedNovel
        }
        let api = try service(for: account)
        try await api.addCloudFavorite(providerId: providerId, novelId: novelId, folderId: folder.id)
        guard activeAccount == account else { return }
        let saved = compact(novel, folderID: folder.id)
        novels.removeAll { $0.id == saved.id }
        novels.insert(saved, at: 0)
        recordEdit(id: saved.id, saved: saved)
        saveCache(novels, for: account)
        errorMessage = nil
    }

    func remove(_ novel: Novel, account: String) async throws {
        guard let providerId = novel.providerId,
              let novelId = novel.novelId,
              let folderID = folderID(for: novel) else {
            throw NoveliaFavoritesError.favoriteFolderUnavailable
        }
        let api = try service(for: account)
        try await api.removeCloudFavorite(providerId: providerId, novelId: novelId, folderId: folderID)
        guard activeAccount == account else { return }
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
        guard let account, activeAccount == account else { return }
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

    private func cachedNovels(for account: String) -> [Novel] {
        guard let data = defaults.data(forKey: cacheKey(for: account)),
              let saved = try? JSONDecoder().decode([Novel].self, from: data) else { return [] }
        return saved
    }

    private func saveCache(_ novels: [Novel], for account: String) {
        guard let data = try? JSONEncoder().encode(novels.map {
            compact($0, folderID: $0.cloudFavoriteFolderID ?? "")
        }) else { return }
        defaults.set(data, forKey: cacheKey(for: account))
    }

    private func compact(_ novel: Novel, folderID: String) -> Novel {
        Novel(
            id: novel.id,
            title: novel.title,
            author: novel.author,
            summary: novel.summary,
            genres: novel.genres,
            chapters: novel.chapters.map {
                NovelChapter(id: $0.id, title: $0.title, originalText: "", translatedText: "")
            },
            accent: novel.accent,
            providerId: novel.providerId,
            novelId: novel.novelId,
            cloudFavoriteFolderID: folderID.isEmpty ? nil : folderID,
            translationChapterCounts: novel.translationChapterCounts,
            totalCharacters: novel.totalCharacters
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
