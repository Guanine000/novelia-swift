// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import NoveliaIOSCore

@MainActor
final class ReadingSessionTests: XCTestCase {
    func testBookIdentityPreferenceKeysAndContentVersion() {
        let online = ReadingBookIdentity(
            source: .online(novelID: "syosetu/n1234", providerID: "syosetu"),
            contentVersion: "bilingual|gpt"
        )
        let txt = ReadingBookIdentity(
            source: .txt(fileHash: "abc123", adjustmentRevision: 2),
            contentVersion: "proj:v1"
        )
        let epub = ReadingBookIdentity(
            source: .epub(fileHash: "def456", webNovelID: "syosetu/n1234"),
            contentVersion: "proj:v1"
        )

        XCTAssertEqual(online.preferenceKey, "online:syosetu/n1234")
        XCTAssertEqual(txt.preferenceKey, "txt:abc123")
        XCTAssertEqual(epub.preferenceKey, "epub:def456")

        let updatedOnline = online.withContentVersion("translated|sakura")
        XCTAssertEqual(updatedOnline.bookKey, online.bookKey)
        XCTAssertNotEqual(updatedOnline, online)
    }

    func testOpenLoadActivateAndRejectStaleConcurrentChapterLoads() {
        var events: [ReadingSessionEvent] = []
        let coordinator = ReadingSessionCoordinator { events.append($0) }
        let book = ReadingBookIdentity(source: .online(novelID: "n1", providerID: "syosetu"))

        let binding = coordinator.open(book: book, engine: .scroll, restoring: true)
        XCTAssertTrue(coordinator.isCurrent(binding))
        XCTAssertEqual(
            coordinator.state,
            .opening(sessionID: binding.sessionID, book: book, engine: .scroll, isRestoring: true)
        )

        let ch1 = ReadingChapterIdentity(index: 0, stableID: "c1")
        let ch2 = ReadingChapterIdentity(index: 1, stableID: "c2")
        let load1 = try! XCTUnwrap(coordinator.beginChapterLoad(chapter: ch1, for: binding))
        XCTAssertTrue(coordinator.isCurrent(load1))

        let load2 = try! XCTUnwrap(coordinator.beginChapterLoad(chapter: ch2, for: binding))
        XCTAssertFalse(coordinator.isCurrent(load1))
        XCTAssertTrue(coordinator.isCurrent(load2))

        // 迟到的第一章回调必须被拒绝，不能覆盖当前目标章。
        XCTAssertFalse(coordinator.completeChapterLoad(load1))
        XCTAssertTrue(coordinator.completeChapterLoad(load2, restoring: false))
        XCTAssertEqual(
            coordinator.state,
            .active(sessionID: binding.sessionID, book: book, chapter: ch2, engine: .scroll, isRestoring: false)
        )
        XCTAssertEqual(events, [
            .opened(sessionID: binding.sessionID, book: book, engine: .scroll),
            .chapterActivated(sessionID: binding.sessionID, book: book, chapter: ch2, engine: .scroll, isRestoring: false)
        ])
    }

    func testRestoreDoesNotCommitSyncedPositionUntilRealNavigation() {
        var events: [ReadingSessionEvent] = []
        let coordinator = ReadingSessionCoordinator { events.append($0) }
        let book = ReadingBookIdentity(source: .epub(fileHash: "h1", webNovelID: nil))
        let ch0 = ReadingChapterIdentity(index: 0)
        let ch1 = ReadingChapterIdentity(index: 1)

        let binding = coordinator.open(book: book, initialChapter: ch0, engine: .native, restoring: true)
        XCTAssertEqual(events.count, 2)

        // 恢复态下的 relayout 和 restore 均不得触发同步进度提交。
        XCTAssertFalse(coordinator.commitPosition(chapter: ch0, cause: .relayout, for: binding))
        XCTAssertFalse(coordinator.commitPosition(chapter: ch0, cause: .restore, for: binding))
        XCTAssertEqual(
            coordinator.state,
            .active(sessionID: binding.sessionID, book: book, chapter: ch0, engine: .native, isRestoring: false)
        )
        XCTAssertEqual(events.count, 2)

        // 真实翻页与朗读导航允许提交并推进章节。
        XCTAssertTrue(coordinator.commitPosition(chapter: ch1, cause: .turn, for: binding))
        XCTAssertTrue(coordinator.commitPosition(chapter: ch1, cause: .speech, for: binding))
        XCTAssertEqual(events.suffix(2), [
            .positionCommitted(sessionID: binding.sessionID, book: book, chapter: ch1, engine: .native, cause: .turn),
            .positionCommitted(sessionID: binding.sessionID, book: book, chapter: ch1, engine: .native, cause: .speech)
        ])
    }

    func testSuspendedPositionCommitsBlockWritesUntilResumed() {
        var events: [ReadingSessionEvent] = []
        let coordinator = ReadingSessionCoordinator { events.append($0) }
        let book = ReadingBookIdentity(source: .txt(fileHash: "t1", adjustmentRevision: 0))
        let ch0 = ReadingChapterIdentity(index: 0)
        let binding = coordinator.open(book: book, initialChapter: ch0, engine: .scroll, restoring: false)

        coordinator.setPositionCommitSuspended(true)
        XCTAssertFalse(coordinator.commitPosition(chapter: ch0, cause: .turn, for: binding))
        XCTAssertFalse(coordinator.commitPosition(chapter: ch0, cause: .jump, for: binding))

        coordinator.setPositionCommitSuspended(false)
        XCTAssertTrue(coordinator.commitPosition(chapter: ch0, cause: .jump, for: binding))
        XCTAssertEqual(events.last, .positionCommitted(
            sessionID: binding.sessionID,
            book: book,
            chapter: ch0,
            engine: .scroll,
            cause: .jump
        ))
    }

    func testSwitchEnginePreservesSessionIDAndInvalidatesOldBindingAndLoads() {
        var events: [ReadingSessionEvent] = []
        let coordinator = ReadingSessionCoordinator { events.append($0) }
        let book = ReadingBookIdentity(source: .online(novelID: "n2", providerID: "syosetu"), contentVersion: "v1")
        let ch0 = ReadingChapterIdentity(index: 0, stableID: "c0")

        let scrollBinding = coordinator.open(book: book, initialChapter: ch0, engine: .scroll, restoring: false)
        let staleLoad = try! XCTUnwrap(coordinator.beginChapterLoad(chapter: ch0, for: scrollBinding))

        let readiumBinding = try! XCTUnwrap(coordinator.switchEngine(to: .readium, contentVersion: "v2", restoring: true))
        XCTAssertEqual(readiumBinding.sessionID, scrollBinding.sessionID)
        XCTAssertFalse(coordinator.isCurrent(scrollBinding))
        XCTAssertFalse(coordinator.isCurrent(staleLoad))
        XCTAssertTrue(coordinator.isCurrent(readiumBinding))

        // 旧引擎的迟到加载与提交全部被拒绝。
        XCTAssertFalse(coordinator.completeChapterLoad(staleLoad))
        XCTAssertFalse(coordinator.commitPosition(chapter: ch0, cause: .turn, for: scrollBinding))
        // 新引擎尚未激活章节前也不能直接提交位置。
        XCTAssertFalse(coordinator.commitPosition(chapter: ch0, cause: .turn, for: readiumBinding))

        let newLoad = try! XCTUnwrap(coordinator.beginChapterLoad(chapter: ch0, for: readiumBinding))
        XCTAssertTrue(coordinator.completeChapterLoad(newLoad, restoring: false))
        XCTAssertTrue(coordinator.commitPosition(chapter: ch0, cause: .turn, for: readiumBinding))

        let updatedBook = book.withContentVersion("v2")
        XCTAssertTrue(events.contains(.engineSwitched(
            sessionID: scrollBinding.sessionID,
            book: updatedBook,
            from: .scroll,
            to: .readium
        )))
    }

    func testUpdateBookAndContentVersionRejectDifferentBookAndInvalidateOldBinding() {
        var events: [ReadingSessionEvent] = []
        let coordinator = ReadingSessionCoordinator { events.append($0) }
        let txtV0 = ReadingBookIdentity(source: .txt(fileHash: "hashA", adjustmentRevision: 0), contentVersion: "p0")
        let txtV1 = ReadingBookIdentity(source: .txt(fileHash: "hashA", adjustmentRevision: 1), contentVersion: "p1")
        let otherBook = ReadingBookIdentity(source: .txt(fileHash: "hashB", adjustmentRevision: 0), contentVersion: "p0")

        let binding0 = coordinator.open(book: txtV0, initialChapter: .init(index: 2), engine: .native, restoring: false)
        XCTAssertNil(coordinator.updateBook(otherBook))
        XCTAssertTrue(coordinator.isCurrent(binding0))

        let binding1 = try! XCTUnwrap(coordinator.updateBook(txtV1, restoring: true))
        XCTAssertEqual(binding1.sessionID, binding0.sessionID)
        XCTAssertFalse(coordinator.isCurrent(binding0))
        XCTAssertTrue(coordinator.isCurrent(binding1))
        XCTAssertEqual(events.last, .contentVersionChanged(sessionID: binding0.sessionID, book: txtV1, engine: .native))
    }

    func testSwitchingBooksClosesPreviousSessionAndRejectsOldCallbacks() {
        var events: [ReadingSessionEvent] = []
        let coordinator = ReadingSessionCoordinator { events.append($0) }
        let bookA = ReadingBookIdentity(source: .online(novelID: "A", providerID: nil))
        let bookB = ReadingBookIdentity(source: .online(novelID: "B", providerID: nil))

        let bindingA = coordinator.open(book: bookA, initialChapter: .init(index: 0, stableID: "a0"), engine: .scroll, restoring: false)
        let loadA = try! XCTUnwrap(coordinator.beginChapterLoad(chapter: .init(index: 1, stableID: "a1"), for: bindingA))

        let bindingB = coordinator.open(book: bookB, initialChapter: .init(index: 0, stableID: "b0"), engine: .scroll, restoring: false)
        XCTAssertNotEqual(bindingA.sessionID, bindingB.sessionID)
        XCTAssertFalse(coordinator.isCurrent(bindingA))
        XCTAssertFalse(coordinator.isCurrent(loadA))
        XCTAssertFalse(coordinator.completeChapterLoad(loadA))
        XCTAssertFalse(coordinator.commitPosition(chapter: .init(index: 1, stableID: "a1"), cause: .turn, for: bindingA))
        XCTAssertFalse(coordinator.markSpeechHandoff(for: bindingA))

        XCTAssertEqual(events, [
            .opened(sessionID: bindingA.sessionID, book: bookA, engine: .scroll),
            .chapterActivated(sessionID: bindingA.sessionID, book: bookA, chapter: .init(index: 0, stableID: "a0"), engine: .scroll, isRestoring: false),
            .closed(sessionID: bindingA.sessionID, book: bookA, reason: .switchedBook),
            .opened(sessionID: bindingB.sessionID, book: bookB, engine: .scroll),
            .chapterActivated(sessionID: bindingB.sessionID, book: bookB, chapter: .init(index: 0, stableID: "b0"), engine: .scroll, isRestoring: false)
        ])
    }

    func testSpeechHandoffAndCloseRejectSubsequentCallbacks() {
        var events: [ReadingSessionEvent] = []
        let coordinator = ReadingSessionCoordinator { events.append($0) }
        let book = ReadingBookIdentity(source: .epub(fileHash: "e1", webNovelID: nil))
        let chapter = ReadingChapterIdentity(index: 3)

        let binding = coordinator.open(book: book, initialChapter: chapter, engine: .readium, restoring: false)
        let inFlightLoad = try! XCTUnwrap(coordinator.beginChapterLoad(chapter: .init(index: 4), for: binding))

        XCTAssertTrue(coordinator.markSpeechHandoff(for: binding))
        coordinator.close(reason: .exited)
        // 重复关闭应为无副作用。
        coordinator.close(reason: .exited)

        XCTAssertEqual(coordinator.state, .closed(sessionID: binding.sessionID, book: book, reason: .exited))
        XCTAssertFalse(coordinator.isCurrent(binding))
        XCTAssertFalse(coordinator.isCurrent(inFlightLoad))
        XCTAssertNil(coordinator.beginChapterLoad(chapter: .init(index: 5), for: binding))
        XCTAssertFalse(coordinator.completeChapterLoad(inFlightLoad))
        XCTAssertFalse(coordinator.commitPosition(chapter: chapter, cause: .turn, for: binding))
        XCTAssertFalse(coordinator.markSpeechHandoff(for: binding))
        XCTAssertNil(coordinator.switchEngine(to: .native))
        XCTAssertNil(coordinator.updateContentVersion("v2"))

        XCTAssertEqual(events, [
            .opened(sessionID: binding.sessionID, book: book, engine: .readium),
            .chapterActivated(sessionID: binding.sessionID, book: book, chapter: chapter, engine: .readium, isRestoring: false),
            .speechHandedOff(sessionID: binding.sessionID, book: book, chapter: chapter, engine: .readium),
            .closed(sessionID: binding.sessionID, book: book, reason: .exited)
        ])
    }

    func testIndependentCoordinatorsRejectEachOthersTokens() {
        let first = ReadingSessionCoordinator()
        let second = ReadingSessionCoordinator()
        let book = ReadingBookIdentity(source: .online(novelID: "same", providerID: nil))
        let chapter = ReadingChapterIdentity(index: 0, stableID: "c0")

        let binding1 = first.open(book: book, initialChapter: chapter, engine: .scroll, restoring: false)
        let binding2 = second.open(book: book, initialChapter: chapter, engine: .scroll, restoring: false)
        let load1 = try! XCTUnwrap(first.beginChapterLoad(chapter: chapter, for: binding1))

        XCTAssertFalse(second.isCurrent(binding1))
        XCTAssertFalse(second.isCurrent(load1))
        XCTAssertFalse(first.isCurrent(binding2))
        XCTAssertNil(second.beginChapterLoad(chapter: chapter, for: binding1))
        XCTAssertFalse(second.completeChapterLoad(load1))
    }
}
