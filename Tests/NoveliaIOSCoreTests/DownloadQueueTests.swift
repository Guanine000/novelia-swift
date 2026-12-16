// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import NoveliaIOSCore

@MainActor
final class DownloadQueueTests: XCTestCase {
    private final class Gate {
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { continuation in
                continuations.append(continuation)
            }
        }

        func open() {
            isOpen = true
            let pending = continuations
            continuations.removeAll()
            for continuation in pending {
                continuation.resume()
            }
        }
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 2.0) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testFileLaneRespectsMaxConcurrencyAndPumpsNextTask() async {
        let queue = DownloadQueue(maxConcurrentFiles: 2, maxConcurrentOfflineChapters: 1)
        let g1 = Gate()
        let g2 = Gate()
        let g3 = Gate()

        XCTAssertTrue(queue.enqueue(id: "web:1", kind: .webNovel, lane: .file, title: "书1", subtitle: "EPUB") { report in
            report(0.5, "下载中 50%")
            await g1.wait()
        })
        XCTAssertTrue(queue.enqueue(id: "wenku:2", kind: .wenkuVolume, lane: .file, title: "书2", subtitle: "第1卷") { _ in
            await g2.wait()
        })
        XCTAssertTrue(queue.enqueue(id: "web:3", kind: .webNovel, lane: .file, title: "书3", subtitle: "EPUB") { _ in
            await g3.wait()
        })

        // 重复入队正在进行/排队的任务应被忽略。
        XCTAssertFalse(queue.enqueue(id: "web:1", kind: .webNovel, lane: .file, title: "书1", subtitle: "EPUB") { _ in })
        XCTAssertFalse(queue.enqueue(id: "web:3", kind: .webNovel, lane: .file, title: "书3", subtitle: "EPUB") { _ in })

        XCTAssertEqual(queue.runningCount, 2)
        XCTAssertEqual(queue.queuedCount, 1)
        XCTAssertEqual(queue.items.first(where: { $0.id == "web:3" })?.status, .queued)

        // 放行第 1 个任务，第 3 个任务应自动进入运行。
        g1.open()
        await waitUntil { queue.items.first(where: { $0.id == "web:1" })?.status == .completed }
        await waitUntil { queue.items.first(where: { $0.id == "web:3" })?.status == .running }
        XCTAssertEqual(queue.runningCount, 2)
        XCTAssertEqual(queue.queuedCount, 0)

        g2.open()
        g3.open()
        await waitUntil { queue.activeCount == 0 }
        XCTAssertEqual(queue.completedItems.count, 3)
    }

    func testOfflineChaptersLaneRunsSequentially() async {
        let queue = DownloadQueue(maxConcurrentFiles: 2, maxConcurrentOfflineChapters: 1)
        let g1 = Gate()
        let g2 = Gate()
        var started: [String] = []

        queue.enqueue(id: "offline:a:1", kind: .offlineChapters, lane: .offlineChapters, title: "离线1", subtitle: "1-20章", accountScope: "account:a") { _ in
            started.append("1")
            await g1.wait()
        }
        queue.enqueue(id: "offline:a:2", kind: .offlineChapters, lane: .offlineChapters, title: "离线2", subtitle: "1-10章", accountScope: "account:a") { _ in
            started.append("2")
            await g2.wait()
        }

        await waitUntil { started == ["1"] }
        XCTAssertEqual(queue.items.first(where: { $0.id == "offline:a:1" })?.status, .running)
        XCTAssertEqual(queue.items.first(where: { $0.id == "offline:a:2" })?.status, .queued)

        g1.open()
        await waitUntil { started == ["1", "2"] }
        g2.open()
        await waitUntil { queue.activeCount == 0 }
        XCTAssertEqual(queue.completedItems.count, 2)
    }

    func testCancelQueuedTaskAndRetryFailedTask() async {
        let queue = DownloadQueue(maxConcurrentFiles: 1, maxConcurrentOfflineChapters: 1)
        let g1 = Gate()
        var cancelledWhileQueued = false

        queue.enqueue(id: "web:1", kind: .webNovel, lane: .file, title: "书1", subtitle: "EPUB") { _ in
            await g1.wait()
        }
        queue.enqueue(
            id: "web:2",
            kind: .webNovel,
            lane: .file,
            title: "书2",
            subtitle: "EPUB",
            onCancelWhileQueued: { cancelledWhileQueued = true }
        ) { _ in }

        queue.cancel(id: "web:2")
        XCTAssertTrue(cancelledWhileQueued)
        XCTAssertEqual(queue.items.first(where: { $0.id == "web:2" })?.status, .cancelled)

        // 失败任务可重试并成功完成。
        var attempts = 0
        queue.enqueue(id: "web:fail", kind: .webNovel, lane: .file, title: "失败书", subtitle: "EPUB") { _ in
            attempts += 1
            if attempts == 1 {
                throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "网络超时"])
            }
        }
        g1.open()
        await waitUntil { queue.items.first(where: { $0.id == "web:fail" })?.status == .failed("网络超时") }
        XCTAssertEqual(queue.failedCount, 1)

        XCTAssertTrue(queue.retry(id: "web:fail"))
        await waitUntil { queue.items.first(where: { $0.id == "web:fail" })?.status == .completed }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(queue.failedCount, 0)

        queue.clearFinished()
        XCTAssertTrue(queue.items.isEmpty)
    }

    func testSyncAccountScopeCancelsOnlyOtherAccountsOfflineTasks() async {
        let queue = DownloadQueue(maxConcurrentFiles: 2, maxConcurrentOfflineChapters: 1)
        let fileGate = Gate()
        let aliceGate = Gate()

        queue.enqueue(id: "web:public", kind: .webNovel, lane: .file, title: "整本", subtitle: "EPUB", accountScope: nil) { _ in
            await fileGate.wait()
        }
        queue.enqueue(id: "offline:alice:1", kind: .offlineChapters, lane: .offlineChapters, title: "Alice 章节", subtitle: "1-20章", accountScope: "account:alice") { _ in
            await aliceGate.wait()
        }

        queue.syncAccountScope("account:bob")

        // Alice 的离线章节任务被取消并移除，公共整本下载不受影响。
        XCTAssertNil(queue.items.first(where: { $0.id == "offline:alice:1" }))
        XCTAssertEqual(queue.items.first(where: { $0.id == "web:public" })?.status, .running)

        aliceGate.open()
        fileGate.open()
        await waitUntil { queue.activeCount == 0 }
    }
}
