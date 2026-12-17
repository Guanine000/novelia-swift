// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import NoveliaIOSCore

final class ReadingHistoryRulesTests: XCTestCase {
    private typealias Rules = ReadingHistoryRules

    private func novel(_ id: String) -> Novel {
        Novel(id: id, title: "标题", author: "作者", summary: "", genres: [],
              chapters: [NovelChapter(id: "c", title: "章节", originalText: "正文", translatedText: "")],
              accent: .moss, providerId: "p", novelId: id)
    }

    private func record(_ id: String, chapter: String = "c", index: Int = 0) -> WebNovelLocalReadRecord? {
        Rules.localRecord(novel: novel(id), chapterID: chapter, chapterIndex: index,
                          chapterTitle: "", readAt: Date(timeIntervalSinceReferenceDate: 42))
    }

    func testValidationAndCompactRecord() throws {
        XCTAssertNil(record(""))
        XCTAssertNil(record("a", chapter: ""))
        XCTAssertNil(record("a", index: -1))
        let saved = try XCTUnwrap(record("a"))
        XCTAssertNil(saved.chapterTitle)
        XCTAssertTrue(saved.novel.chapters.isEmpty)
        XCTAssertEqual(saved.novel.title, "标题")
        XCTAssertEqual(saved.novel.providerId, "p")
        XCTAssertEqual(saved.novel.novelId, "a")
    }

    func testReplacementMovesToFrontAndPreservesOtherRows() throws {
        let rows = try ["a", "b", "c", "b"].map { try XCTUnwrap(record($0)) }
        let latest = try XCTUnwrap(Rules.localRecord(novel: novel("b"), chapterID: "d", chapterIndex: 3,
                                                     chapterTitle: "第四章", readAt: .distantPast))
        XCTAssertEqual(Rules.inserting(latest, into: rows), [latest, rows[0], rows[2]])
        XCTAssertEqual(latest.chapterTitle, "第四章")
    }

    func testLimitDropsOnlyOldestAt201() throws {
        let rows = try (0...200).map { try XCTUnwrap(record(String($0))) }
        let full = Rules.inserting(rows[0], into: Array(rows[1...199]))
        XCTAssertEqual(full, Array(rows[0...199]))
        XCTAssertEqual(Rules.inserting(rows[200], into: full), [rows[200]] + Array(rows[0...198]))
    }

    func testCloudKeepsFirstOccurrenceAcrossPages() {
        let first = NoveliaCloudReadingHistoryItem(novel: novel("a"), lastReadAt: 1)
        let second = NoveliaCloudReadingHistoryItem(novel: novel("b"), lastReadAt: nil)
        let duplicate = NoveliaCloudReadingHistoryItem(novel: novel("a"), lastReadAt: 2)
        XCTAssertEqual(Rules.deduplicated([first, second, duplicate]), [first, second])
    }

    func testV1ScopesAndCacheKeys() {
        XCTAssertEqual(Rules.localScope(for: nil), "anonymous")
        XCTAssertEqual(Rules.localScope(for: ""), "anonymous")
        XCTAssertEqual(Rules.localScope(for: "anonymous"), "account:anonymous")
        XCTAssertNotEqual(Rules.localScope(for: "a"), Rules.localScope(for: "b"))
        XCTAssertEqual(Rules.cacheKey(for: "a"), "cloudReadingHistory.v1.a")
        XCTAssertEqual(Rules.localReadCacheKey(for: Rules.localScope(for: "a")), "localWebReadHistory.v1.account:a")
    }

    func testV1SnapshotsDecodeWithoutNewOptionalFields() throws {
        // 固定旧缓存形状，避免用当前编码器生成夹具掩盖字段改名。
        let book = #"{"id":"a","title":"标题","author":"作者","summary":"","genres":[],"chapters":[],"accent":"moss","providerId":"p","novelId":"a"}"#
        let local = #"[{"novel":\#(book),"chapterID":"c","chapterIndex":0,"readAt":42}]"#
        let cloud = #"[{"novel":\#(book),"lastReadAt":123}]"#
        let rows = try JSONDecoder().decode([WebNovelLocalReadRecord].self, from: Data(local.utf8))
        XCTAssertEqual(rows, [try XCTUnwrap(record("a"))])
        let items = try JSONDecoder().decode([NoveliaCloudReadingHistoryItem].self, from: Data(cloud.utf8))
        XCTAssertEqual(items, [NoveliaCloudReadingHistoryItem(novel: try XCTUnwrap(rows.first).novel, lastReadAt: 123)])
    }
}
