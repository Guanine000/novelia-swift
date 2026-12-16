// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import NoveliaIOSCore

@MainActor
final class LocalBookReadingSessionTests: XCTestCase {
    func testTXTSwitchEngineAndAdjustmentSuspensionBlockStaleWrites() {
        let session = TXTReadingSession()
        let ch0 = ReadingChapterIdentity(index: 0)
        let ch1 = ReadingChapterIdentity(index: 1)

        session.openOrUpdate(
            fileHash: "txt-hash-1",
            adjustmentRevision: 0,
            rulesFingerprint: "fp-v1",
            chapter: ch0,
            engine: .scroll,
            restoring: false
        )

        var writes = 0
        // 手工目录调整期间禁止写入。
        session.setAdjustmentSuspended(true)
        XCTAssertFalse(session.commitPosition(
            chapter: ch1,
            expectedFileHash: "txt-hash-1",
            expectedRulesFingerprint: "fp-v1",
            expectedEngine: .scroll
        ) { writes += 1 })
        XCTAssertEqual(writes, 0)

        // 手工目录修订号变更后，旧指纹回调必须被拒绝。
        session.setAdjustmentSuspended(false)
        session.openOrUpdate(
            fileHash: "txt-hash-1",
            adjustmentRevision: 1,
            rulesFingerprint: "fp-v2",
            chapter: ch1,
            engine: .scroll,
            restoring: false
        )
        XCTAssertFalse(session.commitPosition(
            chapter: ch1,
            expectedFileHash: "txt-hash-1",
            expectedRulesFingerprint: "fp-v1",
            expectedEngine: .scroll
        ) { writes += 1 })
        XCTAssertTrue(session.commitPosition(
            chapter: ch1,
            expectedFileHash: "txt-hash-1",
            expectedRulesFingerprint: "fp-v2",
            expectedEngine: .scroll
        ) { writes += 1 })
        XCTAssertEqual(writes, 1)

        // 切到原生分页后，旧滚动引擎回调被拒绝。
        session.switchEngine(to: .native)
        XCTAssertFalse(session.commitPosition(
            chapter: ch1,
            expectedFileHash: "txt-hash-1",
            expectedRulesFingerprint: "fp-v2",
            expectedEngine: .scroll
        ) { writes += 1 })
        XCTAssertTrue(session.commitPosition(
            chapter: ch1,
            expectedFileHash: "txt-hash-1",
            expectedRulesFingerprint: "fp-v2",
            expectedEngine: .native
        ) { writes += 1 })
        XCTAssertEqual(writes, 2)

        // 退出后任何迟到回调均被拒绝。
        session.close(reason: .exited)
        XCTAssertFalse(session.commitPosition(
            chapter: ch1,
            expectedFileHash: "txt-hash-1",
            expectedRulesFingerprint: "fp-v2",
            expectedEngine: .native
        ) { writes += 1 })
        XCTAssertEqual(writes, 2)
    }

    func testEPUBRelayoutSuspensionRestoreGuardAndSpeechHandoff() {
        var events: [ReadingSessionEvent] = []
        let session = EPUBReadingSession { events.append($0) }
        let ch0 = ReadingChapterIdentity(index: 0)
        let ch1 = ReadingChapterIdentity(index: 1)

        session.open(
            fileHash: "epub-hash-1",
            webNovelID: "syosetu/n1",
            contentVersion: "proj-0",
            initialChapter: ch0,
            engine: .native,
            restoring: true
        )

        var writes = 0
        // 恢复首帧与重排暂停期间不落盘。
        session.finishRestoration(chapter: ch0)
        session.setRelayoutSuspended(true)
        XCTAssertFalse(session.commitPosition(chapter: ch1, expectedFileHash: "epub-hash-1", cause: .turn) { writes += 1 })
        XCTAssertEqual(writes, 0)

        // 重排结束后正常提交，错误哈希被拒绝。
        session.setRelayoutSuspended(false)
        XCTAssertFalse(session.commitPosition(chapter: ch1, expectedFileHash: "other-hash", cause: .turn) { writes += 1 })
        XCTAssertTrue(session.commitPosition(chapter: ch1, expectedFileHash: "epub-hash-1", cause: .turn) { writes += 1 })
        XCTAssertEqual(writes, 1)

        // 朗读跨页移交保留会话活跃，仍允许朗读推进位置；显式关闭后拒收全部回调。
        XCTAssertTrue(session.markSpeechHandoff())
        XCTAssertTrue(session.commitPosition(chapter: ch1, expectedFileHash: "epub-hash-1", cause: .speech) { writes += 1 })
        XCTAssertEqual(writes, 2)

        session.close(reason: .exited)
        XCTAssertTrue(session.isClosedForExit)
        XCTAssertFalse(session.commitPosition(chapter: ch1, expectedFileHash: "epub-hash-1", cause: .turn) { writes += 1 })
        XCTAssertEqual(writes, 2)
        XCTAssertTrue(events.contains {
            if case .speechHandedOff = $0 { return true }
            return false
        })
        XCTAssertEqual(events.last, .closed(
            sessionID: events.first.flatMap {
                if case let .opened(id, _, _) = $0 { return id }
                return nil
            } ?? UUID(),
            book: ReadingBookIdentity(source: .epub(fileHash: "epub-hash-1", webNovelID: "syosetu/n1"), contentVersion: "proj-0"),
            reason: .exited
        ))
    }
}
