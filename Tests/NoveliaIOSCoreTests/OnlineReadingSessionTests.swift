// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import NoveliaIOSCore

@MainActor
final class OnlineReadingSessionTests: XCTestCase {
    func testScrollAppearRestoreSkipsPositionWriteWhileFreshOpenRecords() {
        let session = OnlineReadingSession()
        let ch0 = ReadingChapterIdentity(index: 0, stableID: "c0")
        let version = OnlineReadingSession.contentVersion(
            mode: "bilingual",
            translationSource: "gpt",
            bilingualOrder: "originalFirst",
            foldIllustrations: false,
            projectionRevision: 0
        )

        session.openIfNeeded(novelID: "n1", providerID: "syosetu", chapter: ch0, engine: .scroll, contentVersion: version)

        var recorded = 0
        session.handleScrollAppear(chapter: ch0, isRestoringSavedPosition: true) { recorded += 1 }
        XCTAssertEqual(recorded, 0)

        let ch1 = ReadingChapterIdentity(index: 1, stableID: "c1")
        XCTAssertTrue(session.handleScrollChapterChanged(chapter: ch1) { recorded += 1 })
        XCTAssertEqual(recorded, 1)
    }

    func testRapidScrollChapterLoadsRejectStaleCompletion() {
        let session = OnlineReadingSession()
        let ch0 = ReadingChapterIdentity(index: 0, stableID: "c0")
        let ch1 = ReadingChapterIdentity(index: 1, stableID: "c1")
        session.openIfNeeded(novelID: "n1", providerID: "syosetu", chapter: ch0, engine: .scroll, contentVersion: "v1")

        let load0 = try! XCTUnwrap(session.beginScrollLoad(chapter: ch0))
        let load1 = try! XCTUnwrap(session.beginScrollLoad(chapter: ch1))

        XCTAssertFalse(session.isCurrent(load0))
        XCTAssertFalse(session.completeScrollLoad(load0))
        XCTAssertTrue(session.isCurrent(load1))
        XCTAssertTrue(session.completeScrollLoad(load1))
    }

    func testSwitchEngineRejectsStalePagedAndScrollCallbacks() async {
        let session = OnlineReadingSession()
        let ch0 = ReadingChapterIdentity(index: 0, stableID: "c0")
        let ch1 = ReadingChapterIdentity(index: 1, stableID: "c1")
        session.openIfNeeded(novelID: "n2", providerID: "syosetu", chapter: ch0, engine: .scroll, contentVersion: "v1")

        let scrollLoad = try! XCTUnwrap(session.beginScrollLoad(chapter: ch0))
        session.switchEngine(to: .readium, contentVersion: "v1")

        XCTAssertFalse(session.isCurrent(scrollLoad))
        XCTAssertFalse(session.completeScrollLoad(scrollLoad))

        var updatedIndices: [Int] = []
        var recordedIndices: [Int] = []
        var pageTurns = 0
        var reportedChapters: [String] = []

        // 首次恢复不写同步进度，但上报阅读历史。
        let accepted0 = session.handlePagedPosition(
            chapter: ch0,
            expectedEngine: .readium,
            expectedVersion: "v1",
            isRestoringSavedPosition: { true },
            onUpdateChapterIndex: { updatedIndices.append(ch0.index) },
            onRecordPosition: { recordedIndices.append(ch0.index) },
            onPageTurn: { pageTurns += 1 },
            onReportHistory: { reportedChapters.append("c0") }
        )
        XCTAssertTrue(accepted0)
        // 同章翻页去重。
        let duplicate0 = session.handlePagedPosition(
            chapter: ch0,
            expectedEngine: .readium,
            expectedVersion: "v1",
            isRestoringSavedPosition: { false },
            onUpdateChapterIndex: { updatedIndices.append(ch0.index) },
            onRecordPosition: { recordedIndices.append(ch0.index) },
            onPageTurn: { pageTurns += 1 },
            onReportHistory: { reportedChapters.append("c0-dup") }
        )
        XCTAssertFalse(duplicate0)
        XCTAssertEqual(pageTurns, 1)

        await Task.yield()
        XCTAssertEqual(updatedIndices, [0])
        XCTAssertEqual(recordedIndices, [])
        XCTAssertEqual(reportedChapters, ["c0"])

        // 切回滚动后，来自 Readium 的迟到分页回调必须被拒绝。
        session.switchEngine(to: .scroll, contentVersion: "v1")
        let stalePaged = session.handlePagedPosition(
            chapter: ch1,
            expectedEngine: .readium,
            expectedVersion: "v1",
            isRestoringSavedPosition: { false },
            onUpdateChapterIndex: { updatedIndices.append(ch1.index) },
            onRecordPosition: { recordedIndices.append(ch1.index) },
            onReportHistory: { reportedChapters.append("c1-stale") }
        )
        XCTAssertFalse(stalePaged)
        await Task.yield()
        XCTAssertEqual(updatedIndices, [0])
        XCTAssertEqual(recordedIndices, [])
        XCTAssertEqual(reportedChapters, ["c0"])
    }

    func testContentVersionChangeRejectsOldPagedReaderCallbacks() {
        let session = OnlineReadingSession()
        let ch0 = ReadingChapterIdentity(index: 0, stableID: "c0")
        session.openIfNeeded(novelID: "n3", providerID: "syosetu", chapter: ch0, engine: .native, contentVersion: "v1")

        session.updateContentVersion("v2")

        var called = false
        let stale = session.handlePagedPosition(
            chapter: ch0,
            expectedEngine: .native,
            expectedVersion: "v1",
            isRestoringSavedPosition: { false },
            onUpdateChapterIndex: { called = true },
            onRecordPosition: { called = true }
        )
        XCTAssertFalse(stale)
        XCTAssertFalse(called)

        let fresh = session.handlePagedPosition(
            chapter: ch0,
            expectedEngine: .native,
            expectedVersion: "v2",
            isRestoringSavedPosition: { false },
            onUpdateChapterIndex: { called = true },
            onRecordPosition: { called = true }
        )
        XCTAssertTrue(fresh)
        XCTAssertTrue(called)
    }

    func testCloseCancelsPendingHistoryReportAndBlocksReopenByLateCallback() async {
        let session = OnlineReadingSession()
        let ch0 = ReadingChapterIdentity(index: 0, stableID: "c0")
        session.openIfNeeded(novelID: "n4", providerID: "syosetu", chapter: ch0, engine: .readium, contentVersion: "v1")

        var reported = false
        let accepted = session.handlePagedPosition(
            chapter: ch0,
            expectedEngine: .readium,
            expectedVersion: "v1",
            isRestoringSavedPosition: { false },
            onUpdateChapterIndex: {},
            onRecordPosition: {},
            onReportHistory: { reported = true }
        )
        XCTAssertTrue(accepted)

        // 立刻退出：尚未执行的历史上报任务应被取消，且后续迟到回调不得重新打开已关闭会话。
        session.close(reason: .exited)
        await Task.yield()
        XCTAssertFalse(reported)

        session.ensureOpenedIfIdle(novelID: "n4", providerID: "syosetu", chapter: ch0, engine: .readium, contentVersion: "v1")
        let late = session.handlePagedPosition(
            chapter: ReadingChapterIdentity(index: 1, stableID: "c1"),
            expectedEngine: .readium,
            expectedVersion: "v1",
            isRestoringSavedPosition: { false },
            onUpdateChapterIndex: { reported = true },
            onRecordPosition: { reported = true },
            onReportHistory: { reported = true }
        )
        XCTAssertFalse(late)
        XCTAssertFalse(reported)
    }
}

extension OnlineReadingSessionTests {
    func testLocalAnchorRelocationAndFallback() throws {
        let body = String(repeating: "原文", count: 35) + "这里是重要段落，包含🌙和文字。" + String(repeating: "尾声", count: 40)
        let point = try XCTUnwrap(OnlineChapterAnchor(chapterID: "c", text: body, offset: 78))
        XCTAssertEqual(point.resolve(in: body), 78)
        XCTAssertEqual(point.resolve(in: "新段落" + body), 81)
        XCTAssertEqual(point.resolve(in: String(repeating: "译", count: 200)), Int((200 * point.fraction).rounded()))
        XCTAssertNil(point.resolve(in: ""))
        XCTAssertNil(OnlineChapterAnchor(chapterID: "c", text: "", offset: 1))
    }

    func testLocalAnchorScopeAndChapterOnlyCompatibility() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = ReadingProgressStore.chapterKey(novelID: "n")
        defaults.set(4, forKey: key)
        func read(_ account: String, _ chapter: String) -> OnlineChapterAnchor? {
            OnlineChapterAnchor.read(defaults, book: "n", account: account, chapter: chapter)
        }
        XCTAssertNil(read("a", "4"))
        let point = try XCTUnwrap(OnlineChapterAnchor(chapterID: "4", text: "甲乙丙丁", offset: 2))
        point.save(defaults, book: "n", account: "a")
        XCTAssertEqual(read("a", "4"), point)
        XCTAssertNil(read("b", "4"))
        XCTAssertNil(read("a", "5"))
        XCTAssertEqual(defaults.integer(forKey: key), 4)
    }
}
