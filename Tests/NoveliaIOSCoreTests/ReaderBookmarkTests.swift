import Foundation
import XCTest
@testable import NoveliaIOSCore

@MainActor
final class ReaderBookmarkTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ReaderBookmarkTests-\(UUID())")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testOnlineParagraphsSurviveReorderAndSourceChange() throws {
        let store = ReaderBookmarkStore(directory: directory)
        let key = "online:one"
        XCTAssertThrowsError(try store.add(bookKey: key, chapterIndex: 0, progression: 0, chapterTitle: nil, snippet: "无章节"))
        let mark = try store.add(bookKey: key, chapterIndex: 0, progression: 0.5,
                                 chapterTitle: "第一章", snippet: "灯塔亮了", chapterID: "a")
        try store.add(bookKey: key, chapterIndex: 0, progression: 0.8, chapterTitle: nil, snippet: "天亮了", chapterID: "a")
        let repeated = try store.add(bookKey: key, chapterIndex: 2, progression: 0.5,
                                     chapterTitle: "章节改名", snippet: "灯塔亮了", chapterID: "a")
        XCTAssertEqual(mark.id, repeated.id)
        let saved = ReaderBookmarkStore(directory: directory)
        XCTAssertEqual(saved.matchingBookmarks(for: key, chapter: 4, chapterID: "a", in: 0.4..<0.6), [mark])
        XCTAssertFalse(saved.hasBookmark(for: key, chapter: 0, chapterID: "b", in: 0..<1))
        let target = ReaderPassage(chapter: 4, bookmark: mark)
        XCTAssertEqual(target.offset(in: "🌊灯塔亮了。"), 2)
        XCTAssertEqual(target.offset(in: "完全改写"), 2)
        XCTAssertEqual(saved.bookmarks(for: key).count, 2)
        var invalid = mark
        invalid.chapterID = nil
        XCTAssertFalse(invalid.isValid)
    }

    func testOnlineExcerptNeverPaintsUnrelatedTranslation() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let draft = try store.prepare(bookKey: "online:test", chapterIndex: 1, chapterID: "chapter",
            progression: 0.5, range: NSRange(location: 2, length: 2), quote: "灯塔",
            chapterText: "看到灯塔", projectionIdentity: "original")
        try store.commit(draft, color: .yellow, note: "线索")
        let item = try XCTUnwrap(store.annotations(for: "online:test", chapter: 3, chapterID: "chapter").first)
        XCTAssertTrue(store.annotations(for: "online:test", chapter: 1, chapterID: "other").isEmpty)
        let target = ReaderPassage(chapter: 3, annotation: item)
        XCTAssertEqual(target.match(in: "远方的灯塔")?.location, 3)
        XCTAssertNil(target.match(in: "远方的高楼"))
        XCTAssertEqual(target.offset(in: "远方的高楼"), 2)
        XCTAssertEqual(item.quote, "灯塔")
        XCTAssertEqual(item.note, "线索")
        var multi = item
        multi.quote = "灯塔\n海面"
        multi.startUTF16 = 0
        multi.endUTF16 = 5
        XCTAssertEqual(ReaderAnnotationResolver.resolve(multi, in: "灯塔海面"), NSRange(location: 0, length: 4))
        XCTAssertNil(ReaderAnnotationResolver.resolve(multi, in: "灯塔山顶"))
    }

    func testAddRemoveAndPersist() throws {
        let store = ReaderBookmarkStore(directory: directory)
        let date = Date(timeIntervalSince1970: 100)
        let first = try store.add(bookKey: "epub:a", chapterIndex: 2, progression: 0.4, chapterTitle: "第二章",
                              snippet: "第一行\n第二行", now: date)
        try store.add(bookKey: "epub:a", chapterIndex: 0, progression: 1.5, chapterTitle: nil, snippet: "", now: date)
        try store.add(bookKey: "txt:b", chapterIndex: 0, progression: 0, chapterTitle: nil, snippet: "", now: date)
        XCTAssertEqual(store.bookmarks(for: "epub:a").map(\.chapterIndex), [0, 2], "sorted by chapter")
        XCTAssertEqual(store.bookmarks(for: "epub:a").first?.chapterProgression, 1, "progression is clamped")
        XCTAssertEqual(first.snippet, "第一行 第二行", "snippets are flattened to one line")
        XCTAssertEqual(store.bookmarks(for: "epub:a", chapter: 2, in: 0.3..<0.5).map(\.id), [first.id])
        XCTAssertTrue(store.bookmarks(for: "epub:a", chapter: 2, in: 0.5..<0.6).isEmpty)

        try store.remove(first.id, now: date.addingTimeInterval(10))
        XCTAssertEqual(store.bookmarks(for: "epub:a").count, 1)
        XCTAssertEqual(store.records[first.id.uuidString]?.isDeleted, true, "deletion is kept as a tombstone for sync")
        let reopened = ReaderBookmarkStore(directory: directory)
        XCTAssertEqual(reopened.records, store.records)
        XCTAssertTrue(ReaderBookmarkStore().records.isEmpty, "without a directory nothing is persisted")
    }

    func testReopenedDeletionSurvivesMergeWithOlderBackup() throws {
        let store = ReaderBookmarkStore(directory: directory)
        let now = Date(timeIntervalSince1970: 100)
        let mark = try store.add(bookKey: "txt:a", chapterIndex: 1, progression: 0.3,
                                 chapterTitle: nil, snippet: "原书签", now: now)
        let backup = store.records
        try store.remove(mark.id, now: now.addingTimeInterval(1))
        let reopened = ReaderBookmarkStore(directory: directory)
        try reopened.applySynced(backup)
        let restored = ReaderBookmarkStore(directory: directory)
        XCTAssertTrue(restored.bookmarks(for: "txt:a").isEmpty)
        XCTAssertEqual(restored.records[mark.id.uuidString]?.isDeleted, true)
    }

    func testFailedAddDoesNotPublishAndCanBeRetried() throws {
        // 用普通文件占住目录，确定性制造写盘失败，不依赖权限或磁盘剩余空间。
        try Data("not a directory".utf8).write(to: directory)
        let store = ReaderBookmarkStore(directory: directory)
        XCTAssertThrowsError(try store.add(bookKey: "txt:a", chapterIndex: 0, progression: 0,
                                           chapterTitle: nil, snippet: "test"))
        XCTAssertTrue(store.records.isEmpty)
        try FileManager.default.removeItem(at: directory)
        let added = try store.add(bookKey: "txt:a", chapterIndex: 0, progression: 0,
                                  chapterTitle: nil, snippet: "retry")
        XCTAssertEqual(ReaderBookmarkStore(directory: directory).records[added.id.uuidString], added)
    }

    func testFailedDeleteAndSyncLeavePublishedAndPersistedStateUnchanged() throws {
        let store = ReaderBookmarkStore(directory: directory)
        let first = try store.add(bookKey: "txt:a", chapterIndex: 0, progression: 0,
                                  chapterTitle: nil, snippet: "first")
        let second = try store.add(bookKey: "txt:a", chapterIndex: 0, progression: 0.2,
                                   chapterTitle: nil, snippet: "second")
        let saved = store.records
        let file = directory.appendingPathComponent("bookmarks.json")
        let backup = directory.appendingPathComponent("saved.json")
        try FileManager.default.moveItem(at: file, to: backup)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.remove([first.id, second.id]))
        XCTAssertEqual(store.records, saved)
        let remote = try ReaderBookmarkStore().add(bookKey: "txt:b", chapterIndex: 1, progression: 0,
                                                   chapterTitle: nil, snippet: "remote")
        XCTAssertThrowsError(try store.applySynced([remote.id.uuidString: remote]))
        XCTAssertEqual(store.records, saved)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: backup, to: file)
        XCTAssertEqual(ReaderBookmarkStore(directory: directory).records, saved)
        try store.remove([first.id, second.id])
        XCTAssertTrue(store.bookmarks(for: "txt:a").isEmpty)
        XCTAssertTrue(ReaderBookmarkStore(directory: directory).bookmarks(for: "txt:a").isEmpty)
    }

    func testMergeKeepsNewerAndRejectsInvalidRemoteRecords() {
        let id = UUID()
        func mark(_ seconds: TimeInterval, deleted: Bool? = nil, progression: Double = 0.2) -> ReaderBookmark {
            ReaderBookmark(id: id, bookKey: "epub:a", chapterIndex: 1, chapterProgression: progression, chapterTitle: nil,
                           snippet: "", createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: seconds),
                           deleted: deleted)
        }
        let local = [id.uuidString: mark(10)]
        XCTAssertEqual(ReaderBookmark.merged(local, [id.uuidString: mark(20, deleted: true)])[id.uuidString]?.isDeleted, true)
        XCTAssertEqual(ReaderBookmark.merged(local, [id.uuidString: mark(10, deleted: true)])[id.uuidString]?.isDeleted, false,
                       "equal time keeps the local record")
        XCTAssertEqual(ReaderBookmark.merged(local, [id.uuidString: mark(30, progression: .nan)]), local, "invalid data is ignored")
        XCTAssertEqual(ReaderBookmark.merged(local, ["other": mark(30)]), local, "the key must match the bookmark ID")
        let decoded = try? JSONDecoder().decode(ReaderBookmark.self, from: Data(#"{"id":"\#(id.uuidString)","bookKey":"txt:x","chapterIndex":0,"chapterProgression":0,"snippet":"","createdAt":0,"updatedAt":0}"#.utf8))
        XCTAssertEqual(decoded?.isDeleted, false, "records without the deleted flag decode")
    }

    func testHasBookmarkMatchesChapterIDRangeAndTombstone() throws {
        let store = ReaderBookmarkStore(directory: directory)
        let now = Date(timeIntervalSince1970: 200)
        let byIndex = try store.add(bookKey: "epub:b", chapterIndex: 1, progression: 0.25,
                                    chapterTitle: "第一章", snippet: "段首", now: now)
        let byID = try store.add(bookKey: "webepub:c", chapterIndex: 2, progression: 0.5,
                                 chapterTitle: "第二章", snippet: "稳定章节", now: now, chapterID: "ch-stable-2")

        // 按章序号与页范围匹配（包含 lowerBound，不包含 upperBound）
        XCTAssertTrue(store.hasBookmark(for: "epub:b", chapter: 1, in: 0.25..<0.4))
        XCTAssertTrue(store.hasBookmark(for: "epub:b", chapter: 1, in: 0.1..<0.3))
        XCTAssertTrue(store.hasBookmark(for: "epub:b", chapter: 1, in: (0.25 + 1e-5)..<0.4))
        XCTAssertFalse(store.hasBookmark(for: "epub:b", chapter: 1, in: (0.25 + 1e-3)..<0.4))
        XCTAssertFalse(store.hasBookmark(for: "epub:b", chapter: 1, in: 0.1..<0.25))
        XCTAssertFalse(store.hasBookmark(for: "epub:b", chapter: 2, in: 0.1..<0.4))

        // 提供稳定 chapterID 时优先按 chapterID 匹配（即使章序号不同）
        XCTAssertTrue(store.hasBookmark(for: "webepub:c", chapter: 99, chapterID: "ch-stable-2", in: 0.4..<0.6))
        XCTAssertFalse(store.hasBookmark(for: "webepub:c", chapter: 2, chapterID: "ch-other", in: 0.4..<0.6))

        // 删除墓碑后不再视为当前页已有书签
        try store.remove(byIndex.id, now: now.addingTimeInterval(5))
        try store.remove(byID.id, now: now.addingTimeInterval(5))
        XCTAssertFalse(store.hasBookmark(for: "epub:b", chapter: 1, in: 0.25..<0.4))
        XCTAssertFalse(store.hasBookmark(for: "webepub:c", chapter: 99, chapterID: "ch-stable-2", in: 0.4..<0.6))
    }

    /// 下拉书签写入页首比例后，翻回同一页的微小进度抖动仍应命中（下界容差），
    /// 但超过容差的上一页书签不能被吞进当前页；页内上界覆盖整页，吸收向上抖动。
    func testMatchingBookmarksToleratesRevisitJitterAtPageStart() throws {
        let store = ReaderBookmarkStore(directory: directory)
        let now = Date(timeIntervalSince1970: 400)
        let pageWidth = 0.04
        let mark = try store.add(bookKey: "epub:j", chapterIndex: 0, progression: 0.2,
                                 chapterTitle: nil, snippet: "页首", now: now)
        // 翻回同一页：进度略高于写入值（向上抖动），仍在整页范围内。
        XCTAssertTrue(store.hasBookmark(for: "epub:j", chapter: 0, in: 0.20002..<(0.20002 + pageWidth)))
        // 进度略低于写入值但在下界容差内（5e-5），仍命中。
        XCTAssertTrue(store.hasBookmark(for: "epub:j", chapter: 0, in: 0.19998..<0.24))
        // 当前页下界高于写入值且超过容差：写入书签属于上一页，不命中。
        XCTAssertFalse(store.hasBookmark(for: "epub:j", chapter: 0, in: 0.2001..<0.24))
        // 写入值恰为当前页下界时恒命中（== lowerBound 兜底）。
        XCTAssertTrue(store.hasBookmark(for: "epub:j", chapter: 0, in: 0.2..<0.24))
        try store.remove(mark.id, now: now.addingTimeInterval(1))
        XCTAssertFalse(store.hasBookmark(for: "epub:j", chapter: 0, in: 0.2..<0.24))
    }

    /// Readium 实时页换算：分页偏移取整到最近页首（翻页动画停在页中也不写入页内进度），
    /// 与 Readium `utils.js` 的 `scrollX / scrollWidth` 同口径；滚动模式用原始偏移；无效尺寸退回 nil。
    func testLivePageProgressionSnapsToPageStart() {
        // 430pt 视口，4 页内容：第 2 页偏移 430 → 0.25，第 3 页 860 → 0.5。
        XCTAssertEqual(ReadiumLivePage.progression(offset: 430, viewport: 430, total: 1720, scroll: false), 0.25)
        XCTAssertEqual(ReadiumLivePage.progression(offset: 860, viewport: 430, total: 1720, scroll: false), 0.5)
        // 翻页动画尚未停稳（偏移落在页中）时取最近页首，不会把 0.3125 这样的页内进度写进书签。
        XCTAssertEqual(ReadiumLivePage.progression(offset: 480, viewport: 430, total: 1720, scroll: false), 0.25)
        XCTAssertEqual(ReadiumLivePage.progression(offset: 650, viewport: 430, total: 1720, scroll: false), 0.5)
        // 末页偏移等于 total - viewport，不超过 1。
        XCTAssertEqual(ReadiumLivePage.progression(offset: 1290, viewport: 430, total: 1720, scroll: false), 0.75)
        // 滚动模式保留原始偏移。
        XCTAssertEqual(ReadiumLivePage.progression(offset: 250, viewport: 430, total: 2000, scroll: true), 0.125)
        // 内容不足一屏时恒为 0；无效尺寸返回 nil。
        XCTAssertEqual(ReadiumLivePage.progression(offset: 0, viewport: 430, total: 300, scroll: false), 0.0)
        XCTAssertNil(ReadiumLivePage.progression(offset: 0, viewport: 0, total: 1000, scroll: false))
        XCTAssertNil(ReadiumLivePage.progression(offset: .nan, viewport: 430, total: 1000, scroll: false))
        XCTAssertNil(ReadiumLivePage.progression(offset: 0, viewport: 430, total: .infinity, scroll: false))
    }

    func testMatchingBookmarksReturnsAllInRangeForAtomicRemoval() throws {
        let store = ReaderBookmarkStore(directory: directory)
        let now = Date(timeIntervalSince1970: 300)
        let first = try store.add(bookKey: "epub:m", chapterIndex: 0, progression: 0.2,
                                  chapterTitle: "序章", snippet: "一", now: now)
        let second = try store.add(bookKey: "epub:m", chapterIndex: 0, progression: 0.25,
                                   chapterTitle: "序章", snippet: "二", now: now)
        let other = try store.add(bookKey: "epub:m", chapterIndex: 0, progression: 0.6,
                                  chapterTitle: "序章", snippet: "三", now: now)

        let matched = store.matchingBookmarks(for: "epub:m", chapter: 0, in: 0.2..<0.3)
        XCTAssertEqual(matched.map(\.id), [first.id, second.id])

        try store.remove(matched.map(\.id), now: now.addingTimeInterval(5))
        XCTAssertFalse(store.hasBookmark(for: "epub:m", chapter: 0, in: 0.2..<0.3))
        XCTAssertEqual(store.records[first.id.uuidString]?.isDeleted, true)
        XCTAssertEqual(store.records[second.id.uuidString]?.isDeleted, true)
        XCTAssertTrue(store.hasBookmark(for: "epub:m", chapter: 0, in: 0.5..<0.7))
        XCTAssertEqual(store.bookmarks(for: "epub:m").map(\.id), [other.id])
    }
}
