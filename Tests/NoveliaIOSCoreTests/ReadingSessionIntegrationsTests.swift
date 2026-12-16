// SPDX-License-Identifier: GPL-3.0-only
import Combine
import XCTest
@testable import NoveliaIOSCore

@MainActor
final class ReadingSessionIntegrationsTests: XCTestCase {
    private final class SpyRecorder: ReadingTimeRecording {
        var isRecordingEnabled = true
        var recordingEnabledChanges: AnyPublisher<Bool, Never> { Just(true).eraseToAnyPublisher() }
        var checkpoints: [UUID] = []
        var ends: [UUID] = []

        func begin(id: UUID, book: ReadingBook) {}
        func checkpoint(id: UUID) { checkpoints.append(id) }
        func end(id: UUID) { ends.append(id) }
    }

    func testMultiObserverIsolationAndRemoval() {
        let coordinator = ReadingSessionCoordinator()
        var first: [ReadingSessionEvent] = []
        var second: [ReadingSessionEvent] = []

        let id1 = coordinator.addObserver { first.append($0) }
        let id2 = coordinator.addObserver { second.append($0) }

        let book = ReadingBookIdentity(source: .online(novelID: "n1", providerID: nil))
        _ = coordinator.open(book: book, initialChapter: .init(index: 0, stableID: "c0"), engine: .scroll, restoring: false)
        XCTAssertEqual(first.count, 2)
        XCTAssertEqual(second.count, 2)

        coordinator.removeObserver(id1)
        coordinator.close(reason: .exited)
        XCTAssertEqual(first.count, 2)
        XCTAssertEqual(second.count, 3)

        coordinator.removeObserver(id2)
    }

    func testActivityBridgeMapsSessionEventsWithoutGlobalBus() {
        let coordinator = ReadingSessionCoordinator()
        let recorder = SpyRecorder()
        let activityID = UUID()
        let bridge = ReadingSessionActivityBridge(coordinator: coordinator, sessionID: activityID, recorder: recorder)

        let book = ReadingBookIdentity(source: .epub(fileHash: "h1", webNovelID: nil))
        let ch0 = ReadingChapterIdentity(index: 0)
        let ch1 = ReadingChapterIdentity(index: 1)

        // 恢复首帧不应触发多余 checkpoint。
        let binding = coordinator.open(book: book, initialChapter: ch0, engine: .native, restoring: true)
        XCTAssertTrue(recorder.checkpoints.isEmpty)
        XCTAssertTrue(recorder.ends.isEmpty)

        // 真实翻页触发 checkpoint；朗读移交不应触发 end。
        XCTAssertTrue(coordinator.commitPosition(chapter: ch1, cause: .turn, for: binding))
        XCTAssertEqual(recorder.checkpoints, [activityID])
        XCTAssertTrue(coordinator.markSpeechHandoff(for: binding))
        XCTAssertTrue(recorder.ends.isEmpty)

        // 会话关闭触发 end；detach 后不再接收新事件。
        coordinator.close(reason: .exited)
        XCTAssertEqual(recorder.ends, [activityID])

        bridge.detach()
        _ = coordinator.open(book: book, initialChapter: ch0, engine: .native, restoring: false)
        coordinator.close(reason: .exited)
        XCTAssertEqual(recorder.checkpoints, [activityID])
        XCTAssertEqual(recorder.ends, [activityID])
    }

    func testReadingSessionSnapshotTracksLifecycleStates() {
        let coordinator = ReadingSessionCoordinator()
        XCTAssertEqual(ReadingSessionSnapshot(state: coordinator.state), ReadingSessionSnapshot(state: .idle))

        let book = ReadingBookIdentity(source: .txt(fileHash: "t1", adjustmentRevision: 0))
        let binding = coordinator.open(book: book, initialChapter: nil, engine: .scroll, restoring: true)
        let openingSnapshot = ReadingSessionSnapshot(state: coordinator.state)
        XCTAssertEqual(openingSnapshot.sessionID, binding.sessionID)
        XCTAssertEqual(openingSnapshot.bookKey, "txt:t1")
        XCTAssertNil(openingSnapshot.chapterIndex)
        XCTAssertEqual(openingSnapshot.engine, .scroll)
        XCTAssertTrue(openingSnapshot.isActive)

        let load = try! XCTUnwrap(coordinator.beginChapterLoad(chapter: .init(index: 4), for: binding))
        XCTAssertTrue(coordinator.completeChapterLoad(load, restoring: false))
        let activeSnapshot = ReadingSessionSnapshot(state: coordinator.state)
        XCTAssertEqual(activeSnapshot.chapterIndex, 4)
        XCTAssertTrue(activeSnapshot.isActive)

        coordinator.close(reason: .exited)
        let closedSnapshot = ReadingSessionSnapshot(state: coordinator.state)
        XCTAssertFalse(closedSnapshot.isActive)
        XCTAssertNil(closedSnapshot.chapterIndex)
    }
}
