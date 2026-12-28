#!/usr/bin/env python3
"""通过注入的服务测试生产功能 Store 与章节缓存。

使用隔离的偏好设置与合成数据；不访问账号、书库或网络。
"""
from pathlib import Path
import re
import json
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
layout = json.loads((root/'scripts/source_layout.json').read_text())
core = root / 'Sources/NoveliaIOSCore'
app = root / 'iOSApp'
code = '\n'.join((root / layout[name]).read_text() for name in [
    'TestStorage.swift', 'ControlledRequest.swift', 'SyntheticBookFactory.swift',
    'DiagnosticContext.swift', 'ShareableLogPolicy.swift',
    'APIConfiguration.swift', 'Novel.swift', 'WenkuNovel.swift',
    'NoveliaAPIClient.swift', 'NoveliaAPISessionAndDTOs.swift', 'ForumAPIClient.swift', 'APIServices.swift', 'NoveliaServices.swift'])
code += '\n' + '\n'.join((root / layout[name]).read_text() for name in [
    'RequestGeneration.swift', 'DiscoverStore.swift', 'FavoritesStore.swift', 'WebNovelBookshelf.swift',
    'ReadingHistoryRules.swift', 'ReadingHistoryStore.swift'])
forum = (root / layout['ForumStore.swift']).read_text()
code += '\n' + forum[forum.index('@MainActor\nfinal class ForumStore'):]
wenku = (root / layout['WenkuStore.swift']).read_text()
code += '\n' + wenku[wenku.index('@MainActor\nfinal class WenkuStore'):]
code += '\n' + (core / 'Support/SettingsKeys.swift').read_text()
code += '\n' + (core / 'Support/FileContentHash.swift').read_text()
code += '\n' + (core / 'Features/Community/ReplyPaging.swift').read_text()
code += '\n' + (core / 'Features/Reader/OnlineChapterOfflineStore.swift').read_text()

# 未覆盖的协议方法生成为显式失败，而不是回退到生产实现。
# 下方被覆盖的方法实现合成后台行为。
protocols = (root / layout['APIServices.swift']).read_text().split('@MainActor\nprotocol AccountSessionProviding')[0]
methods = re.findall(r'    func [\s\S]*?(?:async throws(?: -> [^\n]+)?)\n', protocols)
custom = {'searchNovels', 'siteRankedNovels', 'chapter', 'searchWenku',
          'cloudFavoriteFolders', 'cloudWenkuFavoriteFolders', 'cloudFavorites',
          'cloudWenkuFavorites', 'cloudReadingHistory', 'readingHistoryPaused',
          'updateWebReadingHistory', 'novelForContinuation', 'categories', 'posts',
          'setReadingHistoryPaused', 'clearReadingHistory', 'deleteReadingHistory',
          'addCloudFavorite', 'removeCloudFavorite'}
unused = ''
for signature in methods:
    name = re.search(r'func (\w+)', signature)[1]
    if name not in custom:
        unused += signature.rstrip() + ' { throw TestError.unexpectedCall("' + name + '") }\n'
code += r'''
import Combine

enum TestError: Error { case unexpectedCall(String) }
@MainActor final class TestAccountSession: AccountSessionProviding {
    var sessionIdentity: AccountSessionIdentity? = AccountSessionIdentity(account: "alice")
    var isRefreshing = false
    func matchesAccount(_ account: String) -> Bool { username == account }
    func refreshSession() async -> Bool { true }
    func logout() { sessionIdentity = nil }
}
actor Backend: NovelCatalogService, NovelContentService, WenkuCatalogService,
    FavoritesService, ReadingHistoryService, NovelDownloadService, BookCommentsService, ForumService {
    var calls: [String: Int] = [:]
    private var pending: (call: String, request: ControlledRequest)?
    private var paused = false
    private var fullPage = false
    private var pauseUnavailable = false
    func configureHistory(full: Bool = false, unavailable: Bool = false) {
        fullPage = full
        pauseUnavailable = unavailable
    }
    // 只阻塞下一次指定的调用，由测试在编辑完成后明确放行。
    func block(_ call: String) -> ControlledRequest {
        precondition(pending == nil)
        let request = ControlledRequest()
        pending = (call, request)
        return request
    }
    func hold(_ call: String) async throws {
        guard let next = pending, next.call == call else { return }
        pending = nil
        try await next.request.hold()
    }
    var lastFilter: NovelCatalogFilter?
    func count(_ name: String) -> Int { calls[name, default: 0] }
    func mark(_ name: String) { calls[name, default: 0] += 1 }
    func searchNovels(query: String, page: Int, exactTag: Bool,
                      filter: NovelCatalogFilter) async throws -> NoveliaRankPage {
        mark("search")
        lastFilter = filter
        try await hold("search")
        return NoveliaRankPage(novels: query == "fallback" ? [] : [SyntheticBookFactory.catalog(query + String(page))], pageCount: 3)
    }
    func siteRankedNovels(page: Int) async throws -> NoveliaRankPage {
        mark("rank")
        try await hold("rank")
        if page == 99 { throw URLError(.badServerResponse) }
        return NoveliaRankPage(novels: [SyntheticBookFactory.catalog("rank" + String(page))], pageCount: 4)
    }
    func chapter(providerId: String, novelId: String, chapterId: String) async throws -> NovelChapter {
        mark("chapter")
        try await hold("chapter")
        return NovelChapter(id: chapterId, title: "Injected", originalText: "Original", translatedText: "译文")
    }
    func searchWenku(query: String, page: Int, pageSize: Int, level: Int) async throws -> WenkuNovelPage {
        mark("wenku")
        try await hold("fallback")
        mark("level-\(level)-\(query)-\(page)")
        return WenkuNovelPage(novels: [WenkuNovelOutline(id: query + String(page), title: "Injected Wenku")], pageCount: 4)
    }
    func cloudFavoriteFolders() async throws -> [NoveliaCloudFolder] {
        mark("folders"); return [NoveliaCloudFolder(id: "folder", title: "Folder")]
    }
    func cloudWenkuFavoriteFolders() async throws -> [NoveliaCloudFolder] {
        mark("wenkuFolders"); return [NoveliaCloudFolder(id: "folder", title: "Folder")]
    }
    func cloudFavorites(folderId: String, page: Int) async throws -> [Novel] {
        mark("favorites")
        try await hold("favorites")
        return [SyntheticBookFactory.catalog().settingCloudFavoriteFolder(folderId)]
    }
    func cloudWenkuFavorites(folderId: String, page: Int, pageSize: Int) async throws -> WenkuNovelPage {
        mark("wenkuFavorites"); try await hold("wenkuFavorites"); return WenkuNovelPage(novels: [], pageCount: 1)
    }
    func addCloudFavorite(providerId: String, novelId: String, folderId: String) async throws { mark("add"); try await hold("add") }
    func removeCloudFavorite(providerId: String, novelId: String, folderId: String) async throws { mark("remove") }
    func cloudReadingHistory(page: Int) async throws -> [NoveliaCloudReadingHistoryItem] {
        mark("history")
        try await hold("history")
        if fullPage {
            return (0..<20).map { NoveliaCloudReadingHistoryItem(novel: SyntheticBookFactory.catalog("page-\(page)-\($0)"), lastReadAt: 1) }
        }
        return [NoveliaCloudReadingHistoryItem(novel: SyntheticBookFactory.catalog(), lastReadAt: 1)]
    }
    func setReadingHistoryPaused(_ value: Bool) async throws { paused = value }
    func clearReadingHistory() async throws { mark("clear"); try await hold("clear") }
    func deleteReadingHistory(providerId: String, novelId: String) async throws { mark("delete") }
    func readingHistoryPaused() async throws -> Bool {
        mark("historyPaused")
        if pauseUnavailable { throw TestError.unexpectedCall("offline") }
        let result = paused
        try await hold("pause")
        return result
    }
    func updateWebReadingHistory(providerId: String, novelId: String, chapterId: String) async throws {
        mark("record")
        try await hold("record")
    }
    func novelForContinuation(providerId: String, novelId: String) async throws -> NoveliaCloudNovelDetail {
        mark("continuation"); return NoveliaCloudNovelDetail(novel: SyntheticBookFactory.catalog(novelId), lastReadChapterID: "one")
    }
    func categories() async throws -> [ForumCategory] {
        mark("categories")
        return try JSONDecoder().decode([ForumCategory].self, from: Data(#"[{"id":1,"slug":"novel","tags":[]}]"#.utf8))
    }
    func posts(page: Int, pageSize: Int, category: String, query: String, sort: ForumSort,
               tagID: Int64?, source: ForumFeedSource) async throws -> ForumPage<ForumPost> {
        try await hold("posts")
        if query == "offline" { throw TestError.unexpectedCall("offline") }
        if source == .favorites {
            let item = try JSONDecoder().decode(ForumPost.self, from: Data(#"{"id":42,"categoryId":1,"title":"old"}"#.utf8))
            return ForumPage(total: 41, items: [item])
        }
        mark("posts"); return ForumPage(total: 0, items: [])
    }
''' + unused + r'''
}
@main struct Checks {
    @MainActor static func main() async throws {
        let preferences = IsolatedDefaults()
        defer { preferences.cleanUp() }
        let defaults = preferences.make()
        let backend = Backend()
        let session = TestAccountSession()
        let discover = DiscoverStore(api: backend, wenku: backend)
        await discover.search(query: "fallback")
        precondition(discover.novels.isEmpty && discover.wenkuNovels.first?.id == "fallback0")
        let before = await backend.count("search")
        await discover.searchIfNeeded(query: "fallback")
        let after = await backend.count("search")
        precondition(before == after, "Returning to results must preserve the loaded query")
        await discover.goTo(page: 2)
        precondition(discover.page == 2 && discover.pageCount == 3)
        precondition(discover.wenkuNovels.isEmpty, "Fallback is only for the first page")
        let filtered = NovelCatalogFilter(kind: .completed, rating: .all, sort: .popular)
        await discover.search(query: "latest", filter: filtered)
        let sentFilter = await backend.lastFilter
        precondition(sentFilter == filtered, "Discovery filters must reach the catalog service")
        precondition(discover.page == 1, "Changing filters must return to the first page")
        let search = await backend.block("search")
        let old = Task { await discover.search(query: "slow") }
        try await search.waitForRequest()
        await discover.search(query: "latest")
        search.release()
        await old.value
        precondition(discover.novels.first?.title == "latest1", "Old results must not overwrite new queries")
        let ranking = RankingStore(api: backend)
        await ranking.loadIfNeeded(page: 2); await ranking.loadIfNeeded(page: 2)
        let rankings = await backend.count("rank")
        precondition(rankings == 1 && ranking.novels.first?.title == "rank2")

        // 排行旧请求在新页仍加载时失败，不能发布错误或提前清掉加载标记。
        let staleRank = await backend.block("rank")
        let obsolete = Task { await ranking.load(page: 99) }
        try await staleRank.waitForRequest()
        let newRank = await backend.block("rank")
        let current = Task { await ranking.load(page: 3) }
        try await newRank.waitForRequest()
        staleRank.release()
        await obsolete.value
        precondition(ranking.isLoading && ranking.errorMessage == nil && ranking.novels.isEmpty)
        newRank.release()
        await current.value
        precondition(!ranking.isLoading && ranking.novels.first?.title == "rank3")

        // 迟到的成功响应不能改变已缓存页码，当前请求的真实错误仍需展示。
        let delayedPage = await backend.block("rank")
        let late = Task { await ranking.load(page: 1) }
        try await delayedPage.waitForRequest()
        await ranking.load(page: 2)
        delayedPage.release()
        await late.value
        let rankCount = await backend.count("rank")
        await ranking.loadIfNeeded(page: 2)
        let rankReused = await backend.count("rank")
        precondition(rankReused == rankCount && ranking.novels.first?.title == "rank2")
        await ranking.load(page: 99)
        precondition(!ranking.isLoading && ranking.errorMessage != nil && ranking.novels.isEmpty)

        // 文库兜底晚于新查询时，不能改写新列表和成功查询标记。
        let fallback = await backend.block("fallback")
        let staleFallback = Task { await discover.search(query: "fallback") }
        try await fallback.waitForRequest()
        await discover.search(query: "current")
        fallback.release()
        await staleFallback.value
        let searches = await backend.count("search")
        await discover.searchIfNeeded(query: "current")
        let reused = await backend.count("search")
        precondition(searches == reused && discover.novels.first?.title == "current1" && discover.wenkuNovels.isEmpty)

        // 主查询为空时，文库兜底取消不能把尚未完成的查询当作成功缓存。
        let interrupted = await backend.block("fallback")
        let cancelled = Task { await discover.search(query: "fallback") }
        try await interrupted.waitForRequest()
        cancelled.cancel()
        interrupted.release()
        await cancelled.value
        precondition(!discover.isLoading && discover.errorMessage == nil)
        await discover.searchIfNeeded(query: "fallback")
        precondition(discover.wenkuNovels.first?.id == "fallback0", "Cancelled fallback must retry")

        let pendingRank = await backend.block("rank")
        let cancelledRank = Task { await ranking.load(page: 4) }
        try await pendingRank.waitForRequest()
        cancelledRank.cancel()
        pendingRank.release()
        await cancelledRank.value
        precondition(!ranking.isLoading && ranking.errorMessage == nil && ranking.novels.isEmpty)
        await ranking.loadIfNeeded(page: 4)
        precondition(ranking.novels.first?.title == "rank4")

        // 页面尚未收到登录变化通知时，旧请求也不能写入同名新会话。
        do {
            let isolated = TestAccountSession()
            let service = Backend()
            let history = ReadingHistoryStore(api: service, session: isolated, defaults: defaults)
            let pending = await service.block("history")
            let old = Task { await history.refresh(account: "alice") }
            try await pending.waitForRequest()
            isolated.sessionIdentity = AccountSessionIdentity(account: "alice")
            pending.release()
            await old.value
            precondition(history.items.isEmpty && !history.isLoading)
            precondition(defaults.data(forKey: "cloudReadingHistory.v1.alice") == nil)

            let pause = await service.block("pause")
            let report = Task { await history.recordRead(novel: SyntheticBookFactory.catalog(), chapterId: "1", account: "alice") }
            try await pause.waitForRequest()
            isolated.sessionIdentity = AccountSessionIdentity(account: "alice")
            pause.release()
            await report.value
            let sent = await service.count("record")
            precondition(sent == 0)

            let shelf = FavoritesStore(api: service, session: isolated, defaults: defaults)
            let edit = await service.block("add")
            let save = Task { try await shelf.add(SyntheticBookFactory.catalog(), to: NoveliaCloudFolder(id: "folder", title: "Folder"), account: "alice") }
            try await edit.waitForRequest()
            isolated.sessionIdentity = AccountSessionIdentity(account: "alice")
            edit.release()
            try await save.value
            precondition(shelf.novels.isEmpty)
            let read = await service.block("favorites")
            let load = Task { await shelf.refresh(account: "alice") }
            try await read.waitForRequest()
            isolated.sessionIdentity = AccountSessionIdentity(account: "alice")
            read.release()
            await load.value
            precondition(shelf.novels.isEmpty && !shelf.isLoading)
            await shelf.refreshIfNeeded(account: "alice")
            precondition(shelf.novels.count == 1)

            let library = WenkuStore(api: service, favorites: service, session: isolated)
            let folders = await service.block("wenkuFavorites")
            let listing = Task { await library.refreshFavorites(account: "alice") }
            try await folders.waitForRequest()
            isolated.sessionIdentity = AccountSessionIdentity(account: "alice")
            folders.release()
            await listing.value
            precondition(library.folders.isEmpty && !library.isLoadingFavorites)
            await library.refreshFavoritesIfNeeded(account: "alice")
            precondition(library.folders.count == 1)

            let forum = ForumStore(api: service, session: isolated)
            let posts = await service.block("posts")
            let privatePosts = Task { await forum.selectSource(.favorites) }
            try await posts.waitForRequest()
            isolated.sessionIdentity = AccountSessionIdentity(account: "alice")
            posts.release()
            await privatePosts.value
            precondition(forum.posts.isEmpty && forum.total == 0 && !forum.isLoadingPosts)
        }

        let favorites = FavoritesStore(api: backend, session: session, defaults: defaults)
        await favorites.refresh(account: "alice")
        precondition(favorites.novels.count == 1)
        try await favorites.add(SyntheticBookFactory.catalog("added"), to: NoveliaCloudFolder(id: "folder", title: "Folder"), account: "alice")
        precondition(favorites.contains(SyntheticBookFactory.catalog("added")))
        try await favorites.remove(SyntheticBookFactory.catalog("added"), account: "alice")
        precondition(!favorites.contains(SyntheticBookFactory.catalog("added")))
        // 刷新期间的增删在刷新结果写入后仍然有效；同账号并发刷新共用一个在途任务。
        let refresh = await backend.block("favorites")
        let beforeCoalesce = await backend.count("favorites")
        let racing = Task { await favorites.refresh(account: "alice") }
        let duplicate = Task { await favorites.refresh(account: "alice") }
        try await refresh.waitForRequest()
        try await favorites.add(SyntheticBookFactory.catalog("raced"), to: NoveliaCloudFolder(id: "folder", title: "Folder"), account: "alice")
        try await favorites.remove(SyntheticBookFactory.catalog(), account: "alice")
        refresh.release()
        await racing.value
        await duplicate.value
        let afterCoalesce = await backend.count("favorites")
        precondition(afterCoalesce - beforeCoalesce == 1, "concurrent refreshes for the same account must coalesce")
        precondition(favorites.contains(SyntheticBookFactory.catalog("raced")) && !favorites.contains(SyntheticBookFactory.catalog()), "edits during refresh survive the refresh result")
        try await favorites.remove(SyntheticBookFactory.catalog("raced"), account: "alice")
        await favorites.refresh(account: "alice")
        precondition(favorites.contains(SyntheticBookFactory.catalog()), "a later refresh reflects the server again")
        let readsBeforeLogout = await backend.count("favorites")
        session.logout()
        await favorites.refresh(account: "alice")
        precondition(favorites.errorMessage != nil)
        let reads = await backend.count("favorites")
        precondition(reads == readsBeforeLogout, "Wrong account must not call backend")
        await favorites.refresh(account: nil)
        precondition(favorites.novels.isEmpty)
        session.sessionIdentity = AccountSessionIdentity(account: "alice")

        let history = ReadingHistoryStore(api: backend, session: session, defaults: defaults)
        // 模拟切换账号后原阅读器的迟到写入，只允许更新原作用域的缓存。
        history.syncAccount("alice")
        history.recordLocalRead(novel: SyntheticBookFactory.catalog("guest"), chapterID: "one",
                                chapterIndex: 0, chapterTitle: nil, accountScope: "anonymous")
        precondition(history.localRecords.isEmpty)
        history.syncAccount(nil)
        precondition(history.localRecords.map { $0.novel.id } == ["guest"])
        history.syncAccount("alice")
        precondition(history.localRecords.isEmpty)
        await history.refresh(account: "alice")
        precondition(history.items.count == 1)
        let continuation = try await history.continuation(for: history.items[0], account: "alice")
        precondition(continuation.chapterIndex == 0 && continuation.didResolveCloudPosition)
        await history.recordRead(novel: SyntheticBookFactory.catalog(), chapterId: "one", account: "alice")
        let records = await backend.count("record")
        precondition(records == 1)
        func cachedHistory() throws -> [NoveliaCloudReadingHistoryItem] {
            try JSONDecoder().decode([NoveliaCloudReadingHistoryItem].self,
                                     from: defaults.data(forKey: "cloudReadingHistory.v1.alice")!)
        }
        let pauseRead = await backend.block("pause")
        let stalePause = Task { await history.refresh(account: "alice") }
        try await pauseRead.waitForRequest()
        try await history.setPaused(true, account: "alice")
        pauseRead.release()
        await stalePause.value
        await history.recordRead(novel: SyntheticBookFactory.catalog("second"), chapterId: "one", account: "alice")
        let pausedCount = await backend.count("record")
        let pausedCache = try cachedHistory()
        precondition(history.isPaused && pausedCount == records && history.items.count == 1 && pausedCache.count == 1)
        try await history.setPaused(false, account: "alice")

        let record = await backend.block("record")
        let lateRecord = Task { await history.recordRead(novel: SyntheticBookFactory.catalog("late"), chapterId: "one", account: "alice") }
        try await record.waitForRequest()
        try await history.setPaused(true, account: "alice")
        try await history.setPaused(false, account: "alice")
        record.release()
        await lateRecord.value
        let unchanged = try cachedHistory()
        precondition(history.items.count == 1 && unchanged.count == 1)

        let historyRead = await backend.block("history")
        let oldList = Task { await history.refresh(account: "alice") }
        try await historyRead.waitForRequest()
        await history.recordRead(novel: SyntheticBookFactory.catalog("recent"), chapterId: "one", account: "alice")
        historyRead.release()
        await oldList.value
        let recent = try cachedHistory()
        precondition(history.items.first?.novel.id == "recent" && recent.first?.novel.id == "recent")

        let beforeClear = await backend.block("record")
        let clearedRecord = Task { await history.recordRead(novel: SyntheticBookFactory.catalog("late"), chapterId: "one", account: "alice") }
        try await beforeClear.waitForRequest()
        try await history.clear(account: "alice")
        beforeClear.release()
        await clearedRecord.value
        let cleared = try cachedHistory()
        precondition(history.items.isEmpty && cleared.isEmpty)

        for operation in ["delete", "clear", "page"] {
            await backend.configureHistory(full: operation == "page")
            await history.refresh(account: "alice")
            let staleRead = await backend.block("history")
            let stale = Task {
                if operation == "page" { await history.loadMore(account: "alice") }
                else { await history.refresh(account: "alice") }
            }
            try await staleRead.waitForRequest()
            if operation == "delete" { try await history.delete(history.items[0], account: "alice") }
            else { try await history.clear(account: "alice") }
            precondition(!history.isLoading && !history.isLoadingMore && !history.canLoadMore)
            staleRead.release()
            await stale.value
            let cache = try cachedHistory()
            precondition(history.items.isEmpty && cache.isEmpty && history.errorMessage == nil)
        }
        // 同名账号重登后，旧会话的写入和清空响应都不能改动新会话的缓存。
        for call in ["record", "clear"] {
            let previous = await backend.block(call)
            let oldSession = Task {
                if call == "record" {
                    await history.recordRead(novel: SyntheticBookFactory.catalog("stale"), chapterId: "one", account: "alice")
                } else {
                    try await history.clear(account: "alice")
                }
            }
            try await previous.waitForRequest()
            session.logout()
            history.syncAccount(nil)
            session.sessionIdentity = AccountSessionIdentity(account: "alice")
            history.syncAccount("alice")
            let fresh = "fresh-" + call
            await history.recordRead(novel: SyntheticBookFactory.catalog(fresh), chapterId: "one", account: "alice")
            let expected = history.items.map { $0.novel.id }
            precondition(expected.first == fresh)
            previous.release()
            try await oldSession.value
            let cache = try cachedHistory()
            precondition(history.items.map { $0.novel.id } == expected && cache.map { $0.novel.id } == expected)
        }
        await backend.configureHistory()
        let pendingRead = await backend.block("history")
        let pending = Task { await history.refresh(account: "alice") }
        try await pendingRead.waitForRequest()
        session.logout(); await history.refresh(account: nil)
        pendingRead.release()
        await pending.value
        precondition(history.items.isEmpty, "Logged-out history must not be restored by an old response")

        session.sessionIdentity = AccountSessionIdentity(account: "bob")
        let beforeBob = await backend.count("record")
        await backend.configureHistory(unavailable: true)
        await history.recordRead(novel: SyntheticBookFactory.catalog(), chapterId: "one", account: "bob")
        await backend.configureHistory()
        try await backend.setReadingHistoryPaused(true)
        await history.recordRead(novel: SyntheticBookFactory.catalog(), chapterId: "one", account: "bob")
        let afterBob = await backend.count("record")
        precondition(history.isPaused && beforeBob == afterBob && history.items.isEmpty)
        try await history.setPaused(false, account: "bob")
        await history.recordRead(novel: SyntheticBookFactory.catalog("new"), chapterId: "one", account: "bob")
        let resumed = await backend.count("record")
        precondition(resumed == beforeBob + 1 && history.items.map { $0.novel.id } == ["new"])

        let wenku = WenkuStore(api: backend, favorites: backend, session: session)
        await wenku.search("test")
        precondition(wenku.novels.first?.id == "test0" && wenku.page == 1)
        await wenku.goTo(page: 2)
        precondition(wenku.novels.first?.id == "test1")
        let oldLevel = await backend.block("fallback")
        let staleWenku = Task { await wenku.search("test", level: .literature) }
        try await oldLevel.waitForRequest()
        await wenku.search(" test ", level: .lightLiterature)
        oldLevel.release()
        await staleWenku.value
        precondition(wenku.page == 1 && wenku.hasLoaded("test", level: .lightLiterature) && !wenku.hasLoaded("test"))
        await wenku.goTo(page: 3)
        let filteredWenku = await backend.count("level-2-test-2")
        precondition(filteredWenku == 1 && wenku.hasLoaded("test", level: .lightLiterature))
        await wenku.search("test")
        let reset = await backend.count("level-0-test-0")
        precondition(reset == 2 && wenku.page == 1 && wenku.hasLoaded("test"))
        let forum = ForumStore(api: backend, session: session)
        await forum.loadCategories(); await forum.selectCategory("novel")
        precondition(forum.categories.count == 1 && forum.posts.isEmpty)

        await forum.selectSource(.favorites)
        await forum.loadPosts(page: 1)
        forum.query = "offline"
        await forum.loadPosts(page: 2)
        precondition(forum.errorMessage != nil && forum.page == 1 && forum.total == 41 && forum.posts.count == 1)
        await forum.selectSource(.all)
        precondition(forum.errorMessage != nil)
        forum.clearError()
        precondition(forum.source == .all && forum.page == 0 && forum.total == 0 && forum.posts.isEmpty)
        forum.query = ""
        await forum.selectSource(.favorites)
        let posts = await backend.block("posts")
        let privatePage = Task { await forum.loadPosts(page: 1) }
        try await posts.waitForRequest()
        forum.accountDidChange()
        posts.release()
        await privatePage.value
        precondition(forum.source == .all && forum.posts.isEmpty && forum.total == 0 && !forum.isLoadingPosts)

        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let directory = library.directory
        let cache = OnlineChapterOfflineStore(directory: directory)
        let listed = SyntheticBookFactory.catalog().chapters[0]
        let chapterRequest = await backend.block("chapter")
        async let first = cache.chapter(listed, book: SyntheticBookFactory.catalog(), account: "alice", service: backend)
        try await chapterRequest.waitForRequest()
        async let second = cache.chapter(listed, book: SyntheticBookFactory.catalog(), account: "alice", service: backend)
        chapterRequest.release()
        let values = try await (first, second)
        precondition(values.0.title == "Injected" && values.1.translatedText == "译文")
        _ = try await cache.chapter(listed, book: SyntheticBookFactory.catalog(), account: "alice", service: backend)
        let chapters = await backend.count("chapter")
        precondition(chapters == 1, "Paged chapter fetching must retain in-flight and completed cache reuse")
        // 清理在途章节只作用于指定账号，迟到结果不能复活已删除的缓存。
        let delayed = await backend.block("chapter")
        let stale = Task { try await cache.chapter(listed, book: SyntheticBookFactory.catalog(), account: "bob", service: backend) }
        try await delayed.waitForRequest()
        try await cache.remove(account: "bob")
        delayed.release()
        do {
            _ = try await stale.value
            preconditionFailure("removed chapter returned")
        } catch is CancellationError {}
        let aliceIDs = await cache.cachedChapterIDs(bookID: SyntheticBookFactory.catalog().id, account: "alice")
        let bobIDs = await cache.cachedChapterIDs(bookID: SyntheticBookFactory.catalog().id, account: "bob")
        precondition(aliceIDs.contains(listed.id) && bobIDs.isEmpty)
        print("Service consumers passed: injected discovery/fallback/paging, stale success/error, cancellation retry, ranking reuse, favorites/session, history/logout/continuation, wenku, forum and chapter cache")
    }
}
'''
with tempfile.TemporaryDirectory(prefix='novelia-service-consumers-') as directory:
    path = Path(directory)
    (path / 'Checks.swift').write_text(code)
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-module-cache-path', str(path / 'cache'),
                    str(path / 'Checks.swift'), '-o', str(path / 'checks')], check=True)
    subprocess.run([str(path / 'checks')], check=True)
