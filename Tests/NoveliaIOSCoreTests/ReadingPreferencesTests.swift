import Combine
import XCTest
@testable import NoveliaIOSCore

final class ReadingPreferencesTests: XCTestCase {
    func testReplacementIsLongestFirstAndNeverRecursive() {
        var projection = ReadingTextProjection()
        projection.replacements = ["小明": "王小明", "王小明": "新名字", "王": "X"]
        XCTAssertEqual(projection.apply("小明和王小明"), "王小明和新名字")
        projection.enabled = false
        XCTAssertEqual(projection.apply("小明"), "小明")
    }
    func testReplacementLongestMatchAndDeletion() {
        var projection = ReadingTextProjection()
        projection.replacements = ["ABC": "2", "AB": "1", "BC": "3", "bad": ""]
        XCTAssertEqual(projection.apply("ABCBC"), "23")
        XCTAssertEqual(projection.apply("a bad word"), "a  word")
        XCTAssertEqual(projection.apply("AB"), "1")
        XCTAssertEqual(projection.apply(""), "")
    }
    func testReplacementCacheFollowsRuleContent() {
        var projection = ReadingTextProjection()
        projection.replacements = ["旧名": "甲"]
        XCTAssertEqual(projection.apply("旧名"), "甲")
        XCTAssertEqual(projection.apply("旧名旧名"), "甲甲")
        projection.replacements = ["旧名": "乙"]
        XCTAssertEqual(projection.apply("旧名"), "乙")
        projection.chinese = .traditional
        XCTAssertEqual(projection.apply("旧名"), "舊名")
        projection.chinese = .simplified
        XCTAssertEqual(projection.apply("舊名"), "乙")
    }
    func testTraditionalConversionCorrectsAmbiguousWords() {
        var projection = ReadingTextProjection(); projection.chinese = .traditional
        XCTAssertEqual(projection.apply("一干二净"), "一乾二淨")
        XCTAssertEqual(projection.apply("你干嘛呢"), "你幹嘛呢")
        XCTAssertEqual(projection.apply("诗云"), "詩云")
        XCTAssertEqual(projection.apply("头发很长"), "頭髮很長")
        // 不引入 OpenCC 的古体用字，保持现有 ICU 用字习惯。
        XCTAssertEqual(projection.apply("吃饭"), "吃飯")
        XCTAssertEqual(projection.apply("刚才"), "剛才")
        XCTAssertEqual(projection.apply("面条"), "麵條")
        XCTAssertEqual(projection.apply("台湾"), "台灣")
        // 繁体默认采用台湾常用词，但只限脱离软件语境也成立的词。
        XCTAssertEqual(projection.apply("软件"), "軟體")
        XCTAssertEqual(projection.apply("网络"), "網路")
        XCTAssertEqual(projection.apply("信息"), "資訊")
        XCTAssertEqual(projection.apply("法律程序"), "法律程序")
    }
    func testSimplifiedConversionIgnoresTraditionalTable() {
        var projection = ReadingTextProjection(); projection.chinese = .simplified
        XCTAssertEqual(projection.apply("頭髮與麵條"), "头发与面条")
    }
    func testChineseAndHTMLPreserveAttributesResourcesAndAnnotation() {
        var projection = ReadingTextProjection(); projection.chinese = .simplified
        XCTAssertEqual(projection.apply("閱讀書籍"), "阅读书籍")
        projection.replacements = ["阅读": "<书&名>"]
        let result = projection.applyHTML("<a href='閱讀.xhtml'>閱讀&amp;書籍</a><script>閱讀</script><style>.閱讀{}</style>")
        XCTAssertTrue(result.contains("href='閱讀.xhtml'"))
        XCTAssertTrue(result.contains("&lt;书&amp;名&gt;"))
        XCTAssertTrue(result.contains("<script>閱讀</script>"))
        XCTAssertTrue(result.contains("<style>.閱讀{}</style>"))
    }
    func testChineseProjectionRewritesHTMLLanguageForCJKGlyphs() {
        var simplified = ReadingTextProjection(); simplified.chinese = .simplified
        XCTAssertEqual(simplified.htmlLanguageTag, "zh-Hans")
        XCTAssertEqual(simplified.preferredCJKFontFamily, "PingFang SC")
        let html = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" lang="ja" xml:lang='zh-TW'>
        <head><title>直骨海</title></head>
        <body lang="ja-JP"><p xml:lang="zh-Hant" data-lang="ja">直骨海</p><span lang="en">Hello</span><!-- <p lang="ja">comment</p> --></body>
        </html>
        """
        let rewritten = simplified.applyHTML(html)
        XCTAssertTrue(rewritten.contains(#"<html xmlns="http://www.w3.org/1999/xhtml" lang="zh-Hans" xml:lang='zh-Hans'>"#))
        XCTAssertTrue(rewritten.contains(#"<body lang="zh-Hans">"#))
        XCTAssertTrue(rewritten.contains(#"<p xml:lang="zh-Hans" data-lang="ja">直骨海</p>"#))
        XCTAssertTrue(rewritten.contains(#"<span lang="en">Hello</span>"#))
        XCTAssertTrue(rewritten.contains(#"<!-- <p lang="ja">comment</p> -->"#))

        let missingLang = #"<html><body><p>直</p></body></html>"#
        XCTAssertTrue(simplified.applyHTML(missingLang).contains(#"<html lang="zh-Hans" xml:lang="zh-Hans">"#))

        var traditional = ReadingTextProjection(); traditional.chinese = .traditional
        XCTAssertEqual(traditional.htmlLanguageTag, "zh-Hant")
        XCTAssertEqual(traditional.preferredCJKFontFamily, "PingFang TC")
        XCTAssertTrue(traditional.applyHTML(#"<html lang="ja"><body><p lang="zh-CN">直</p></body></html>"#)
            .contains(#"<html lang="zh-Hant" xml:lang="zh-Hant"><body><p lang="zh-Hant">直</p></body></html>"#))

        var original = ReadingTextProjection(); original.replacements = ["直": "直"]
        XCTAssertNil(original.htmlLanguageTag)
        XCTAssertNil(original.preferredCJKFontFamily)
        XCTAssertEqual(original.applyHTML(#"<html lang="ja"><body><p lang="zh-TW">直</p></body></html>"#),
                       #"<html lang="ja"><body><p lang="zh-TW">直</p></body></html>"#)
    }
    func testReverseDragRestoresOriginalSelectionAndCancelDirection() {
        let keys = ["a", "b", "c", "d", "e"]
        let selecting = LibraryRangeSelection(original: ["e"], anchor: 1, selects: true)
        XCTAssertEqual(selecting.selection(through: 3, orderedKeys: keys), ["b", "c", "d", "e"])
        XCTAssertEqual(selecting.selection(through: 1, orderedKeys: keys), ["b", "e"])
        let clearing = LibraryRangeSelection(original: ["a", "b", "c", "e"], anchor: 2, selects: false)
        XCTAssertEqual(clearing.selection(through: 0, orderedKeys: keys), ["e"])
        XCTAssertEqual(clearing.selection(through: 2, orderedKeys: keys), ["a", "b", "e"])
    }
    @MainActor func testSingleBookPreferencesNeverOverwriteGlobalAndPersist() {
        let name = "preferences-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!; defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(22.0, forKey: SettingsKey.readerFontSize)
        let settings = ReaderSettings(defaults: defaults)
        settings.activateBook("book-a"); settings.setBookPreferencesEnabled(true); settings.fontSize = 30
        XCTAssertEqual(defaults.double(forKey: SettingsKey.readerFontSize), 22)
        settings.activateBook("book-b"); XCTAssertEqual(settings.fontSize, 22)
        settings.activateBook("book-a"); XCTAssertEqual(settings.fontSize, 30)
        let restored = ReaderSettings(defaults: defaults); restored.activateBook("book-a"); XCTAssertEqual(restored.fontSize, 30)
        restored.setBookPreferencesEnabled(false); XCTAssertEqual(restored.fontSize, 22)
    }
    @MainActor func testTextRulesRemainIndependentFromStyleScope() {
        let name = "text-style-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!; defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(22.0, forKey: SettingsKey.readerFontSize)
        let settings = ReaderSettings(defaults: defaults); settings.activateBook("a")
        var rules = ReadingTextProjection(); rules.replacements = ["旧名": "新名"]
        settings.setProjection(rules)
        XCTAssertFalse(settings.usesBookPreferences); XCTAssertEqual(settings.fontSize, 22)
        settings.setBookPreferencesEnabled(true); settings.fontSize = 30
        settings.setBookPreferencesEnabled(false)
        XCTAssertFalse(settings.usesBookPreferences); XCTAssertEqual(settings.fontSize, 22)
        XCTAssertEqual(settings.projection.apply("旧名"), "新名")
        let reopened = ReaderSettings(defaults: defaults); reopened.activateBook("a")
        XCTAssertFalse(reopened.usesBookPreferences); XCTAssertEqual(reopened.projection, rules)
        reopened.activateBook("b"); XCTAssertEqual(reopened.projection, .init())
    }
    @MainActor func testLegacyBookPreferencesStillEnableStyle() throws {
        let name = "legacy-style-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!; defer { defaults.removePersistentDomain(forName: name) }
        let old: [String: Any] = ["a": ["fontSize": 28, "appearance": "system", "paged": true,
                                     "projection": ["chinese": "original", "enabled": true, "replacements": [:]]]]
        defaults.set(try JSONSerialization.data(withJSONObject: old), forKey: "reader.bookPreferences.v1")
        let settings = ReaderSettings(defaults: defaults); settings.activateBook("a")
        XCTAssertTrue(settings.usesBookPreferences); XCTAssertEqual(settings.fontSize, 28); XCTAssertTrue(settings.pagedTextReading)
    }
    func testOldLocalRecordWithoutVolumeMetadataStillDecodes() throws {
        let old = LocalWenkuEPUB(id: UUID(), title: "旧书", filename: "book.epub", addedAt: Date())
        let decoded = try JSONDecoder().decode(LocalWenkuEPUB.self, from: JSONEncoder().encode(old))
        XCTAssertNil(decoded.parentWenkuID); XCTAssertEqual(decoded.title, old.title)
    }
}

private actor OfflineFixture: NovelContentService {
    var count = 0
    func chapter(providerId: String, novelId: String, chapterId: String) async throws -> NovelChapter {
        count += 1
        return NovelChapter(id: chapterId, title: "测试章", originalText: "原文", translatedText: "译文")
    }
    func requests() -> Int { count }
}
/// 即使请求被取消也等到测试放行才返回，用于覆盖迟到结果与清理之间的竞争。
private actor PausedChapterService: NovelContentService {
    private var release: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func waitForRequest() async {
        if release == nil { await withCheckedContinuation { observer = $0 } }
    }

    func finish() {
        release?.resume()
        release = nil
    }

    func chapter(providerId: String, novelId: String, chapterId: String) async throws -> NovelChapter {
        await withCheckedContinuation { pending in
            release = pending
            observer?.resume()
            observer = nil
        }
        return NovelChapter(id: chapterId, title: "章", originalText: "已下载", translatedText: "")
    }
}

final class OfflineChapterTests: XCTestCase {
    private var prefetchBook: Novel {
        let chapters = (1...6).map { NovelChapter(id: String($0), title: "第\($0)章", originalText: "", translatedText: "") }
        return Novel(id: "book", title: "书", author: "", summary: "", genres: [], chapters: chapters,
                     accent: .ocean, providerId: "source", novelId: "book")
    }

    @MainActor
    func testPrefetchDefaultsAndNetworkPolicy() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ReaderSettings(defaults: defaults)
        XCTAssertFalse(settings.prefetch.allows(connected: true, wifi: true, lowPower: false))
        settings.prefetch.enabled = true
        var policy = ReaderSettings(defaults: defaults).prefetch
        XCTAssertTrue(policy.allows(connected: true, wifi: true, lowPower: false))
        XCTAssertFalse(policy.allows(connected: true, wifi: false, lowPower: false))
        XCTAssertFalse(policy.allows(connected: true, wifi: true, lowPower: true))
        policy.wifiOnly = false
        XCTAssertTrue(policy.allows(connected: true, wifi: false, lowPower: false))
        XCTAssertFalse(policy.allows(connected: false, wifi: false, lowPower: false))
    }

    func testPrefetchWindowSkipsExistingAndRespectsAccount() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = OnlineChapterOfflineStore(directory: directory), service = OfflineFixture(), book = prefetchBook
        _ = try await cache.chapter(book.chapters[2], book: book, account: "a", service: service)
        let policy = ChapterPrefetchPolicy(enabled: true, count: 3)
        for position in [0, 0, 5] {
            try await cache.prefetch(after: position, book: book, account: "a", service: service, policy: policy)
        }
        let reopened = OnlineChapterOfflineStore(directory: directory)
        let saved = try await reopened.entries(account: "a")
        XCTAssertEqual(Set(saved.map { $0.chapter.id }), ["2", "3", "4"])
        XCTAssertEqual(Set(saved.filter { $0.automatic == true }.map { $0.chapter.id }), ["2", "4"])
        let other = try await reopened.entries(account: "b")
        XCTAssertTrue(other.isEmpty)
        let requests = await service.requests()
        XCTAssertEqual(requests, 3)
    }

    func testAutomaticQuotaRejectsOversizeWithoutRemovingManualCopy() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = OnlineChapterOfflineStore(directory: directory), service = OfflineFixture(), book = prefetchBook
        _ = try await cache.chapter(book.chapters[0], book: book, account: "a", service: service)
        do {
            _ = try await cache.chapter(book.chapters[1], book: book, account: "a", service: service, automaticLimit: 1)
            XCTFail("超出上限仍写入")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteOutOfSpace) }
        let ids = await cache.cachedChapterIDs(bookID: book.id, account: "a")
        XCTAssertEqual(ids, ["1"])
    }

    @MainActor
    func testManualQueueInterruptsPrefetchAndRejectsLateResponse() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = DownloadQueue(), service = PausedChapterService(), book = prefetchBook
        let cache = OnlineChapterOfflineStore(directory: directory)
        let work = Task {
            await queue.runPrefetch {
                try? await cache.prefetch(after: 0, book: book, account: "a", service: service,
                                         policy: ChapterPrefetchPolicy(enabled: true, count: 1))
            }
        }
        await service.waitForRequest()
        queue.enqueue(id: "manual", kind: .offlineChapters, lane: .offlineChapters,
                      title: "手动", subtitle: "") { _ in }
        XCTAssertEqual(queue.runningCount, 1)
        await service.finish()
        await work.value
        let entries = try await cache.entries(account: "a")
        XCTAssertTrue(entries.isEmpty)
        queue.setPaused(true)
        await queue.runPrefetch { XCTFail("暂停期间启动了预取") }
    }

    @MainActor
    func testBatchRetainsProgressWithoutAnObserverAndRejectsAnotherBook() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = OnlineChapterOfflineStore(directory: directory)
        let service = PausedChapterService()
        let batch = OfflineChapterBatch()
        let chapter = NovelChapter(id: "chapter", title: "章", originalText: "", translatedText: "")
        func book(_ id: String) -> Novel {
            Novel(id: id, title: id, author: "", summary: "", genres: [], chapters: [chapter],
                  accent: .ocean, providerId: "source", novelId: id)
        }
        let first = book("first")
        batch.start(book: first, range: 0...0, account: "a", cache: cache, service: service) { true }
        await service.waitForRequest()

        batch.start(book: book("second"), range: 0...0, account: "a", cache: cache,
                    service: OfflineFixture()) { true }
        XCTAssertEqual(batch.progress?.bookID, first.id)

        let finished = expectation(description: "原批次继续完成")
        let observer = batch.$progress.first { $0?.isRunning == false }.sink { _ in finished.fulfill() }
        await service.finish()
        await fulfillment(of: [finished], timeout: 3)
        observer.cancel()

        XCTAssertFalse(batch.isRunning)
        XCTAssertEqual(batch.progress?.completed, 1)
        let entries = try await cache.entries(account: "a")
        XCTAssertEqual(entries.map(\.bookID), [first.id])
    }

    private func catalog(_ chapters: [(String, Int64?)]) -> Novel {
        let listed = chapters.map { NovelChapter(id: $0.0, title: "章", originalText: "", translatedText: "", updatedAt: $0.1) }
        return Novel(id: "remote/test/book", title: "书", author: "", summary: "", genres: [], chapters: listed,
                     accent: .ocean, providerId: "test", novelId: "book")
    }

    func testCheckIdentifiesNewMissingBrokenAndUpdatedByStableID() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = OnlineChapterOfflineStore(directory: directory), service = OfflineFixture()
        let original = catalog([("a", 1700000000), ("b", nil), ("c", nil), ("d", nil), ("e", 1700000000)])
        for item in original.chapters where item.id != "b" {
            try await cache.keepChapter(item, book: original, account: "a", service: service, update: false)
        }
        let entries = try await cache.entries(account: "a")
        let broken = try XCTUnwrap(entries.first { $0.chapter.id == "c" })
        try Data("broken".utf8).write(to: directory.appendingPathComponent(broken.id + ".json"))
        let latest = catalog([("d", 1800000000), ("b", nil), ("new", nil), ("a", 1700000001000), ("e", 1700000000000), ("c", nil)])
        try await cache.saveCatalog(latest, account: "a")
        try await cache.saveCatalog(latest, account: "a")
        let report = try await cache.check(latest, account: "a")
        XCTAssertEqual(report.missing, [1])
        XCTAssertEqual(report.added, [2])
        XCTAssertEqual(report.damaged, [5])
        let readable = await cache.cachedChapterIDs(bookID: latest.id, account: "a")
        XCTAssertFalse(readable.contains("c"))
        XCTAssertEqual(report.updated, [3])
        XCTAssertEqual(report.unknown, 1)
        XCTAssertEqual(report.fill, [1, 2, 5])
        let before = await service.requests()
        XCTAssertEqual(before, 4)
        for index in report.fill + report.updated + report.updated {
            try await cache.keepChapter(latest.chapters[index], book: latest, account: "a", service: service, update: true)
        }
        let final = try await cache.check(latest, account: "a")
        XCTAssertTrue(final.fill.isEmpty && final.updated.isEmpty)
        let requests = await service.requests()
        XCTAssertEqual(requests, 8)
    }

    func testAutomaticCleanupStopsLatePrefetchAndMissingFileLeavesIndex() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = OnlineChapterOfflineStore(directory: directory), book = prefetchBook
        let service = PausedChapterService()
        let task = Task {
            try await cache.prefetch(after: 0, book: book, account: "a", service: service,
                                     policy: ChapterPrefetchPolicy(enabled: true, count: 1))
        }
        await service.waitForRequest()
        try await cache.removeAutomatic(account: "a")
        await service.finish()
        do { try await task.value; XCTFail("清理后不应写回预取正文") } catch is CancellationError {}
        let empty = try await cache.entries(account: "a")
        XCTAssertTrue(empty.isEmpty)
        try await cache.keepChapter(book.chapters[0], book: book, account: "a", service: OfflineFixture(), update: false)
        let entries = try await cache.entries(account: "a")
        let old = try XCTUnwrap(entries.first)
        try FileManager.default.removeItem(at: directory.appendingPathComponent(old.id + ".json"))
        _ = try await cache.check(book, account: "a")
        let reopened = OnlineChapterOfflineStore(directory: directory)
        let ids = await reopened.cachedChapterIDs(bookID: book.id, account: "a")
        XCTAssertTrue(ids.isEmpty)
    }

    func testManualKeepSurvivesAutomaticCleanupAndIndexRebuild() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = OnlineChapterOfflineStore(directory: directory), book = prefetchBook, service = OfflineFixture()
        for account in ["a", "b"] {
            try await cache.prefetch(after: 0, book: book, account: account, service: service,
                                     policy: ChapterPrefetchPolicy(enabled: true, count: 2))
        }
        try await cache.keepChapter(book.chapters[1], book: book, account: "a", service: service, update: false)
        try await cache.removeAutomatic(account: "a", bookID: book.id)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("meta/index.json"))
        let reopened = OnlineChapterOfflineStore(directory: directory)
        let kept = try await reopened.entries(account: "a")
        let other = try await reopened.entries(account: "b")
        XCTAssertEqual(kept.map { $0.chapter.id }, ["2"])
        XCTAssertFalse(kept.first?.automatic == true)
        XCTAssertEqual(other.count, 2)
        let requests = await service.requests()
        XCTAssertEqual(requests, 4)
    }

    func testInvalidReplacementPreservesOldChapterAndDuplicateCatalogIsRejected() async throws {
        struct Empty: NovelContentService {
            func chapter(providerId: String, novelId: String, chapterId: String) async throws -> NovelChapter {
                NovelChapter(id: chapterId, title: "空", originalText: " ", translatedText: "")
            }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = OnlineChapterOfflineStore(directory: directory), book = catalog([("a", 1)])
        try await cache.keepChapter(book.chapters[0], book: book, account: "a", service: OfflineFixture(), update: false)
        let newer = catalog([("a", 2)])
        do {
            try await cache.keepChapter(newer.chapters[0], book: newer, account: "a", service: Empty(), update: true)
            XCTFail("空正文不能覆盖可读缓存")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileReadCorruptFile) }
        let old = await cache.cached(book: book, chapter: "a", account: "a")
        XCTAssertEqual(old?.originalText, "原文")
        do {
            _ = try await cache.check(catalog([("a", 1), ("a", 2)]), account: "a")
            XCTFail("重复 ID 不应产生更新任务")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileReadCorruptFile) }
    }

    func testRetryKeepsNextChapterAvailableOnDisk() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OnlineChapterOfflineStore(directory: directory)
        let service = OfflineFixture()
        let first = NovelChapter(id: "a", title: "甲", originalText: "", translatedText: "")
        let next = NovelChapter(id: "b", title: "乙", originalText: "", translatedText: "")
        let book = Novel(id: "book", title: "书", author: "", summary: "", genres: [], chapters: [first, next], accent: .ocean, providerId: "source", novelId: "book")
        _ = try await store.chapter(next, book: book, account: "a", service: service)
        var retry = OnlineChapterRetry()
        retry.request(first.id)
        XCTAssertTrue(retry.consume(for: first.id))
        _ = try await store.chapter(next, book: book, account: "a", service: service, refresh: retry.consume(for: next.id))
        let requests = await service.requests()
        XCTAssertEqual(requests, 1)
        retry.request(first.id)
        XCTAssertFalse(retry.consume(for: next.id))
        XCTAssertFalse(retry.consume(for: first.id))
    }

    func testClearInvalidatesOnlyMatchingPendingRequests() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OnlineChapterOfflineStore(directory: directory)
        let chapter = NovelChapter(id: "chapter", title: "章", originalText: "", translatedText: "")
        func book(_ id: String) -> Novel {
            Novel(id: id, title: id, author: "", summary: "", genres: [], chapters: [chapter], accent: .ocean, providerId: "source", novelId: id)
        }

        for clearWholeAccount in [false, true] {
            let target = book("target")
            let survivor = clearWholeAccount ? target : book("other")
            let survivorAccount = clearWholeAccount ? "b" : "a"
            let removed = PausedChapterService()
            let preserved = PausedChapterService()
            let old = Task { try await store.chapter(chapter, book: target, account: "a", service: removed, refresh: true) }
            let other = Task { try await store.chapter(chapter, book: survivor, account: survivorAccount, service: preserved, refresh: true) }
            await removed.waitForRequest()
            await preserved.waitForRequest()
            try await store.remove(account: "a", bookID: clearWholeAccount ? nil : target.id)
            await removed.finish()
            await preserved.finish()
            do {
                _ = try await old.value
                XCTFail("清理前发起的请求不应恢复已清除的章节")
            } catch is CancellationError {}
            _ = try await other.value
            let cleared = await store.cached(book: target, chapter: chapter.id, account: "a")
            let retained = await store.cached(book: survivor, chapter: chapter.id, account: survivorAccount)
            XCTAssertNil(cleared)
            XCTAssertEqual(retained?.originalText, "已下载")
        }
    }

    func testClearAllRemovesEveryBookOnlyForSelectedAccount() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OnlineChapterOfflineStore(directory: directory)
        let service = OfflineFixture()
        let chapter = NovelChapter(id: "chapter", title: "章", originalText: "", translatedText: "")
        for bookID in ["first", "second"] {
            let book = Novel(id: bookID, title: bookID, author: "", summary: "", genres: [], chapters: [chapter], accent: .ocean, providerId: "source", novelId: bookID)
            for account in ["a", "b"] {
                _ = try await store.chapter(chapter, book: book, account: account, service: service)
            }
        }
        try await store.remove(account: "a")
        let removed = try await store.entries(account: "a")
        let preserved = try await store.entries(account: "b")
        XCTAssertTrue(removed.isEmpty)
        XCTAssertEqual(Set(preserved.map(\.bookID)), ["first", "second"])
        try await store.remove(account: "a")
        let stillPreserved = try await store.entries(account: "b")
        XCTAssertEqual(stillPreserved.count, 2)
    }

    func testDiskCacheReopenAccountIsolationAndClear() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OnlineChapterOfflineStore(directory: directory), fixture = OfflineFixture()
        let listed = NovelChapter(id: "../chapter", title: "章", originalText: "", translatedText: "")
        let novel = Novel(id: "book", title: "书", author: "", summary: "", genres: [], chapters: [listed], accent: .ocean, providerId: "source", novelId: "book")
        _ = try await store.chapter(listed, book: novel, account: "a", service: fixture)
        let reopened = OnlineChapterOfflineStore(directory: directory)
        let cached = await reopened.cached(book: novel, chapter: listed.id, account: "a")
        XCTAssertEqual(cached?.translatedText, "译文")
        let other = await reopened.cached(book: novel, chapter: listed.id, account: "b")
        XCTAssertNil(other)
        _ = try await reopened.chapter(listed, book: novel, account: "a", service: fixture)
        let count = await fixture.requests(); XCTAssertEqual(count, 1)
        try await reopened.remove(account: "a", bookID: novel.id)
        let cleared = await reopened.cached(book: novel, chapter: listed.id, account: "a"); XCTAssertNil(cleared)
    }

    func testOfflineCatalogSnapshotFallbackAndCleanup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OnlineChapterOfflineStore(directory: directory), fixture = OfflineFixture()

        // 1. 仅存在单章缓存（无目录快照）时，cachedCatalog 应从已有缓存章节兜底重建目录。
        let ch1 = NovelChapter(id: "c1", title: "第一章", originalText: "", translatedText: "")
        let legacyBook = Novel(
            id: "remote/syosetu/n1234",
            title: "旧缓存测试书",
            author: "作者",
            summary: "",
            genres: [],
            chapters: [],
            accent: .moss,
            providerId: "syosetu",
            novelId: "n1234"
        )
        _ = try await store.chapter(ch1, book: legacyBook, account: "alice", service: fixture)
        let fallback = await store.cachedCatalog(bookID: legacyBook.id, account: "alice")
        XCTAssertEqual(fallback?.title, "旧缓存测试书")
        XCTAssertEqual(fallback?.providerId, "syosetu")
        XCTAssertEqual(fallback?.novelId, "n1234")
        XCTAssertEqual(fallback?.chapters.map(\.id), ["c1"])
        let otherAccountFallback = await store.cachedCatalog(bookID: legacyBook.id, account: "bob")
        XCTAssertNil(otherAccountFallback)

        // 2. 保存完整目录快照后优先返回快照，并保持 cachedChapterIDs 准确。
        let ch2 = NovelChapter(id: "c2", title: "第二章", originalText: "原文", translatedText: "不应落盘的正文")
        let fullBook = Novel(
            id: legacyBook.id,
            title: "完整目录书",
            author: "作者A",
            summary: "完整简介",
            genres: ["奇幻"],
            chapters: [ch1, ch2],
            accent: .ocean,
            providerId: "syosetu",
            novelId: "n1234"
        )
        try await store.saveCatalog(fullBook, account: "alice")
        let snapshot = await store.cachedCatalog(bookID: legacyBook.id, account: "alice")
        XCTAssertEqual(snapshot?.title, "完整目录书")
        XCTAssertEqual(snapshot?.chapters.map(\.id), ["c1", "c2"])
        XCTAssertTrue(snapshot?.chapters.allSatisfy { $0.originalText.isEmpty && $0.translatedText.isEmpty } ?? false)
        let cachedIDs = await store.cachedChapterIDs(bookID: legacyBook.id, account: "alice")
        XCTAssertEqual(cachedIDs, ["c1"])

        // 3. 清理该书缓存时应一并移除目录快照。
        try await store.remove(account: "alice", bookID: legacyBook.id)
        let afterRemove = await store.cachedCatalog(bookID: legacyBook.id, account: "alice")
        XCTAssertNil(afterRemove)
    }

    func testOfflineMetadataIndexRebuildAndConsistency() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OnlineChapterOfflineStore(directory: directory), fixture = OfflineFixture()
        let ch1 = NovelChapter(id: "c1", title: "第一章", originalText: "", translatedText: "")
        let ch2 = NovelChapter(id: "c2", title: "第二章", originalText: "", translatedText: "")
        let book = Novel(id: "remote/syosetu/n9999", title: "索引测试书", author: "作者", summary: "", genres: [],
                         chapters: [ch1, ch2], accent: .ocean, providerId: "syosetu", novelId: "n9999")

        _ = try await store.chapter(ch1, book: book, account: "alice", service: fixture)
        _ = try await store.chapter(ch2, book: book, account: "alice", service: fixture)

        let indexFile = directory.appendingPathComponent("meta/index.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: indexFile.path))
        let indexedEntries = try await store.entries(account: "alice")
        XCTAssertEqual(indexedEntries.count, 2)
        XCTAssertTrue(indexedEntries.allSatisfy { $0.bytes > 0 })

        // 模拟旧版升级或索引缺失：删除 meta/index.json 后，新实例应自动重建并落盘。
        try FileManager.default.removeItem(at: indexFile)
        let reopened = OnlineChapterOfflineStore(directory: directory)
        let rebuiltIDs = await reopened.cachedChapterIDs(bookID: book.id, account: "alice")
        XCTAssertEqual(rebuiltIDs, ["c1", "c2"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: indexFile.path))

        // 模拟索引文件损坏：写入无效 JSON 后，新实例应自动忽略坏索引并从单章文件重建。
        try Data("not-json".utf8).write(to: indexFile, options: .atomic)
        let recovered = OnlineChapterOfflineStore(directory: directory)
        let recoveredIDs = await recovered.cachedChapterIDs(bookID: book.id, account: "alice")
        XCTAssertEqual(recoveredIDs, ["c1", "c2"])

        // 清理后索引与磁盘同步移除。
        try await recovered.remove(account: "alice", bookID: book.id)
        let afterRemoveIDs = await recovered.cachedChapterIDs(bookID: book.id, account: "alice")
        XCTAssertTrue(afterRemoveIDs.isEmpty)
        let reloadedAfterRemove = OnlineChapterOfflineStore(directory: directory)
        let persistedEntries = try await reloadedAfterRemove.entries(account: "alice")
        XCTAssertTrue(persistedEntries.isEmpty)
    }
}
