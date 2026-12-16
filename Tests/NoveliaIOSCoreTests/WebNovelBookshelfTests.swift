// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import NoveliaIOSCore

final class WebNovelBookshelfTests: XCTestCase {
    private struct StubContentService: NovelContentService {
        let chaptersByID: [String: NovelChapter]
        func chapter(providerId: String, novelId: String, chapterId: String) async throws -> NovelChapter {
            guard let chapter = chaptersByID[chapterId] else {
                throw CocoaError(.fileNoSuchFile)
            }
            return chapter
        }
    }

    private func makeNovel(
        id: String,
        title: String,
        providerId: String = "syosetu",
        novelId: String = "n0001",
        folderID: String? = "default",
        chapters: [NovelChapter] = []
    ) -> Novel {
        Novel(
            id: id,
            title: title,
            author: "作者",
            summary: "简介",
            genres: ["奇幻"],
            chapters: chapters,
            accent: .moss,
            providerId: providerId,
            novelId: novelId,
            cloudFavoriteFolderID: folderID
        )
    }

    func testStablePaletteIndexDeterministicByNovelID() {
        let idA = "remote/syosetu/n1234ab"
        let idB = "remote/kakuyomu/1681733066"
        let first = WebNovelBookshelfLogic.stablePaletteIndex(for: idA, count: 6)
        for _ in 0..<20 {
            XCTAssertEqual(WebNovelBookshelfLogic.stablePaletteIndex(for: idA, count: 6), first)
        }
        XCTAssertTrue((0..<6).contains(first))
        XCTAssertTrue((0..<6).contains(WebNovelBookshelfLogic.stablePaletteIndex(for: idB, count: 6)))
        XCTAssertEqual(WebNovelBookshelfLogic.stablePaletteIndex(for: idA, count: 0), 0)
    }

    func testFavoritesSortedByActualReadTimeUnreadLastPreservingFavoriteOrder() {
        let unreadFirst = makeNovel(id: "remote/syosetu/u1", title: "未读一", novelId: "u1", folderID: "f1")
        let readOlder = makeNovel(id: "remote/syosetu/r1", title: "较早读", novelId: "r1", folderID: "f1")
        let unreadSecond = makeNovel(id: "remote/syosetu/u2", title: "未读二", novelId: "u2", folderID: "f1")
        let readNewer = makeNovel(id: "remote/syosetu/r2", title: "最近读", novelId: "r2", folderID: "f2")
        let original = [unreadFirst, readOlder, unreadSecond, readNewer]

        let history = WebNovelBookshelfLogic.mergedHistory(
            cloudItems: [
                NoveliaCloudReadingHistoryItem(novel: readOlder, lastReadAt: 1_700_000_100)
            ],
            localRecords: [
                WebNovelLocalReadRecord(
                    novel: readNewer,
                    chapterID: "c2",
                    chapterIndex: 1,
                    chapterTitle: "第二章",
                    readAt: Date(timeIntervalSince1970: 1_700_000_500)
                )
            ]
        )

        let sortedAll = WebNovelBookshelfLogic.sortedFavorites(favorites: original, folderID: nil, history: history)
        XCTAssertEqual(sortedAll.map(\.id), [readNewer.id, readOlder.id, unreadFirst.id, unreadSecond.id])
        // 原收藏数组顺序未被修改。
        XCTAssertEqual(original.map(\.id), [unreadFirst.id, readOlder.id, unreadSecond.id, readNewer.id])

        // 按已有收藏夹筛选。
        let sortedF1 = WebNovelBookshelfLogic.sortedFavorites(favorites: original, folderID: "f1", history: history)
        XCTAssertEqual(sortedF1.map(\.id), [readOlder.id, unreadFirst.id, unreadSecond.id])
    }

    func testContinueReadingCandidateHandlesEmptyAndReadButUnfavorited() {
        let favBook = makeNovel(id: "remote/syosetu/fav", title: "已收藏", novelId: "fav")
        let unfavoritedBook = makeNovel(id: "remote/syosetu/unfav", title: "未收藏但最近读过", novelId: "unfav", folderID: nil)

        // 无实际阅读记录时返回 nil（不留空卡）。
        let emptyCandidate = WebNovelBookshelfLogic.continueReadingCandidate(
            history: [],
            favoriteIDs: [favBook.id],
            cachedCatalogs: [favBook.id: favBook]
        )
        XCTAssertNil(emptyCandidate)

        // 最近实际读过的是未收藏作品，依然成为唯一续读候选。
        let history = WebNovelBookshelfLogic.mergedHistory(
            cloudItems: [
                NoveliaCloudReadingHistoryItem(novel: favBook, lastReadAt: 1_700_000_100)
            ],
            localRecords: [
                WebNovelLocalReadRecord(
                    novel: unfavoritedBook,
                    chapterID: "ch-5",
                    chapterIndex: 4,
                    chapterTitle: "第五章",
                    readAt: Date(timeIntervalSince1970: 1_700_000_900)
                )
            ]
        )
        let candidate = WebNovelBookshelfLogic.continueReadingCandidate(
            history: history,
            favoriteIDs: [favBook.id],
            cachedCatalogs: [:]
        )
        XCTAssertEqual(candidate?.novel.id, unfavoritedBook.id)
        XCTAssertEqual(candidate?.isFavorited, false)
        XCTAssertEqual(candidate?.chapterID, "ch-5")
        XCTAssertEqual(candidate?.chapterIndex, 4)
        XCTAssertEqual(candidate?.chapterTitle, "第五章")
    }

    func testCachedBooksAggregatesCatalogOnlyChaptersOnlyAndBoth() {
        let now = Date(timeIntervalSince1970: 1_700_001_000)
        let ch1 = NovelChapter(id: "c1", title: "第一章", originalText: "", translatedText: "")
        let ch2 = NovelChapter(id: "c2", title: "第二章", originalText: "", translatedText: "")

        let bookBoth = makeNovel(id: "remote/syosetu/both", title: "目录与正文都在", novelId: "both", chapters: [ch1, ch2])
        let bookCatalogOnly = makeNovel(id: "remote/syosetu/cat", title: "仅有目录快照", novelId: "cat", chapters: [ch1, ch2])

        let snapshots = [
            OnlineChapterOfflineStore.CatalogSnapshot(account: "account:a", bookID: bookBoth.id, novel: bookBoth, savedAt: now),
            OnlineChapterOfflineStore.CatalogSnapshot(account: "account:a", bookID: bookCatalogOnly.id, novel: bookCatalogOnly, savedAt: now.addingTimeInterval(-10))
        ]
        let entries = [
            OnlineChapterOfflineStore.Entry(
                id: "e1",
                account: "account:a",
                bookID: bookBoth.id,
                bookTitle: bookBoth.title,
                chapter: ch2,
                savedAt: now.addingTimeInterval(5),
                bytes: 2048
            ),
            OnlineChapterOfflineStore.Entry(
                id: "e2",
                account: "account:a",
                bookID: "remote/syosetu/onlych",
                bookTitle: "无快照仅正文",
                chapter: ch1,
                savedAt: now.addingTimeInterval(-20),
                bytes: 1024
            )
        ]

        let items = WebNovelBookshelfLogic.cachedBooks(snapshots: snapshots, entries: entries)
        XCTAssertEqual(items.count, 3)

        let bothItem = items.first { $0.id == bookBoth.id }
        XCTAssertEqual(bothItem?.hasCatalogSnapshot, true)
        XCTAssertEqual(bothItem?.cachedChapterCount, 1)
        XCTAssertEqual(bothItem?.totalCatalogChapterCount, 2)
        XCTAssertEqual(bothItem?.isCatalogOnly, false)
        XCTAssertEqual(bothItem?.isChaptersOnly, false)

        let catOnlyItem = items.first { $0.id == bookCatalogOnly.id }
        XCTAssertEqual(catOnlyItem?.hasCatalogSnapshot, true)
        XCTAssertEqual(catOnlyItem?.cachedChapterCount, 0)
        XCTAssertEqual(catOnlyItem?.isCatalogOnly, true)

        let chaptersOnlyItem = items.first { $0.id == "remote/syosetu/onlych" }
        XCTAssertEqual(chaptersOnlyItem?.hasCatalogSnapshot, false)
        XCTAssertEqual(chaptersOnlyItem?.cachedChapterCount, 1)
        XCTAssertEqual(chaptersOnlyItem?.isChaptersOnly, true)
    }

    func testOfflineResumeNeverAutoJumpsWhenTargetChapterUncached() {
        let ch1 = NovelChapter(id: "c1", title: "第一章", originalText: "", translatedText: "")
        let ch2 = NovelChapter(id: "c2", title: "第二章", originalText: "", translatedText: "")
        let catalog = makeNovel(id: "remote/syosetu/b1", title: "测试书", novelId: "b1", chapters: [ch1, ch2])
        let cachedCh1 = WebNovelCachedChapterSummary(entryID: "e1", chapterID: "c1", title: "第一章", savedAt: Date(), bytes: 512)

        // 续读目标为第二章，但本机只缓存了第一章 -> 必须返回 uncachedOffline，绝不自动跳到第一章。
        let candidateCh2 = WebNovelContinueReadingCandidate(
            novel: catalog,
            chapterID: "c2",
            chapterIndex: 1,
            chapterTitle: "第二章",
            readAt: Date(),
            isFavorited: true,
            cloudItem: nil
        )
        let uncached = WebNovelBookshelfLogic.resolveOfflineResume(
            candidate: candidateCh2,
            catalog: catalog,
            cachedChapterIDs: ["c1"],
            cachedChapters: [cachedCh1]
        )
        XCTAssertEqual(
            uncached,
            .uncachedOffline(
                catalog: catalog,
                targetChapterID: "c2",
                targetChapterIndex: 1,
                targetChapterTitle: "第二章",
                cachedChapters: [cachedCh1]
            )
        )

        // 目录在但正文全未下载 -> 同样返回 uncachedOffline。
        let catalogOnly = WebNovelBookshelfLogic.resolveOfflineResume(
            candidate: candidateCh2,
            catalog: catalog,
            cachedChapterIDs: [],
            cachedChapters: []
        )
        XCTAssertEqual(
            catalogOnly,
            .uncachedOffline(
                catalog: catalog,
                targetChapterID: "c2",
                targetChapterIndex: 1,
                targetChapterTitle: "第二章",
                cachedChapters: []
            )
        )

        // 目标第一章已缓存 -> 允许直接离线打开。
        let candidateCh1 = WebNovelContinueReadingCandidate(
            novel: catalog,
            chapterID: "c1",
            chapterIndex: 0,
            chapterTitle: "第一章",
            readAt: Date(),
            isFavorited: true,
            cloudItem: nil
        )
        let hit = WebNovelBookshelfLogic.resolveOfflineResume(
            candidate: candidateCh1,
            catalog: catalog,
            cachedChapterIDs: ["c1"],
            cachedChapters: [cachedCh1]
        )
        XCTAssertEqual(hit, .openCatalogChapter(novel: catalog, chapterIndex: 0))
    }

    func testEmptyStateDistinguishesOfflineUnavailableFromTrulyEmpty() {
        XCTAssertEqual(
            WebNovelBookshelfLogic.classifyEmptyState(itemCount: 0, isLoading: false, requiresLogin: true, isLoggedIn: false, errorMessage: nil),
            .loginRequired
        )
        XCTAssertEqual(
            WebNovelBookshelfLogic.classifyEmptyState(itemCount: 0, isLoading: false, requiresLogin: true, isLoggedIn: true, errorMessage: "似乎已断开与互联网的连接。"),
            .offlineUnavailable(message: "似乎已断开与互联网的连接。")
        )
        XCTAssertEqual(
            WebNovelBookshelfLogic.classifyEmptyState(itemCount: 0, isLoading: false, requiresLogin: true, isLoggedIn: true, errorMessage: nil),
            .trulyEmpty
        )
        XCTAssertEqual(
            WebNovelBookshelfLogic.classifyEmptyState(itemCount: 2, isLoading: false, requiresLogin: true, isLoggedIn: true, errorMessage: "断网"),
            .none
        )
    }

    @MainActor
    func testOfflineStoreAccountIsolationAndCacheClearPreservesPositionAndBookmarks() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("novelia-shelf-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = OnlineChapterOfflineStore(directory: dir)

        let ch1 = NovelChapter(id: "c1", title: "第一章", originalText: "原文一", translatedText: "译文一")
        let bookA = makeNovel(id: "remote/syosetu/a1", title: "账号A的书", novelId: "a1", chapters: [ch1])
        let bookB = makeNovel(id: "remote/syosetu/b1", title: "账号B的书", novelId: "b1", chapters: [ch1])
        let service = StubContentService(chaptersByID: ["c1": ch1])

        // 账号 A 仅缓存目录快照 + 缓存一章；账号 B 缓存自己的目录快照。
        try await store.saveCatalog(bookA, account: "account:alice")
        _ = try await store.chapter(ch1, book: bookA, account: "account:alice", service: service)
        try await store.saveCatalog(bookB, account: "account:bob")

        let aliceSnapshots = await store.catalogSnapshots(account: "account:alice")
        let bobSnapshots = await store.catalogSnapshots(account: "account:bob")
        let anonSnapshots = await store.catalogSnapshots(account: "anonymous")
        XCTAssertEqual(aliceSnapshots.map(\.bookID), [bookA.id])
        XCTAssertEqual(bobSnapshots.map(\.bookID), [bookB.id])
        XCTAssertTrue(anonSnapshots.isEmpty)

        // 按 entryID 读取正文时严格校验账号，绝不跨账号读取。
        let aliceEntries = try await store.entries(account: "account:alice")
        XCTAssertEqual(aliceEntries.count, 1)
        let loadedForAlice = await store.cachedChapter(entryID: aliceEntries[0].id, account: "account:alice")
        let loadedForBob = await store.cachedChapter(entryID: aliceEntries[0].id, account: "account:bob")
        XCTAssertEqual(loadedForAlice?.translatedText, "译文一")
        XCTAssertNil(loadedForBob)

        // 建立阅读进度与书签，验证清理缓存后二者完全保留。
        let suiteName = "novelia.test.shelf.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let positions = ReadingPositionStore(defaults: defaults)
        positions.recordWeb(id: bookA.id, chapterIndex: 0)
        let bookmarks = ReaderBookmarkStore(directory: nil)
        _ = try bookmarks.add(bookKey: "online:" + bookA.id, chapterIndex: 0, progression: 0.25, chapterTitle: "第一章", snippet: "摘录")

        try await store.remove(account: "account:alice", bookID: bookA.id)

        let aliceAfterClear = await store.catalogSnapshots(account: "account:alice")
        let aliceEntriesAfterClear = try await store.entries(account: "account:alice")
        let bobAfterClear = await store.catalogSnapshots(account: "account:bob")
        XCTAssertTrue(aliceAfterClear.isEmpty)
        XCTAssertTrue(aliceEntriesAfterClear.isEmpty)
        XCTAssertEqual(bobAfterClear.map(\.bookID), [bookB.id])
        XCTAssertEqual(positions.all()["web:\(bookA.id)"]?.chapterIndex, 0)
        XCTAssertEqual(bookmarks.bookmarks(for: "online:" + bookA.id).count, 1)
    }
}
