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

    private func temporarySnapshot() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func addFile(_ id: String, to queue: DownloadQueue, work: @escaping DownloadQueue.WorkClosure = { _ in }) {
        let book = Novel(id: id, title: id, author: "", summary: "", genres: [], chapters: [], accent: .ocean)
        queue.enqueue(id: id, kind: .webNovel, lane: .file, title: id, subtitle: "EPUB",
                      request: .web(book, .original, nil, nil), work: work)
    }

    private func addVolume(_ id: String, to queue: DownloadQueue, source: URL, gate: Gate? = nil) {
        let volume = DownloadRequestSnapshot.Volume(parentID: "work", parentTitle: "work", volumeID: id,
            filename: id, title: id, mode: "zh", translator: "gpt", packaging: "priority", translators: ["gpt"], authors: [])
        queue.enqueue(id: id, kind: .wenkuVolume, lane: .file, title: id, subtitle: id, request: .volume(volume)) { _ in
            let decision = try await queue.requestIntake(id: id, source: source, summary: "目录异常")
            if case .skip = decision { throw CancellationError() }
            await gate?.wait()
        }
    }

    func testPendingIntakeReleasesSlotsSerializesImportsAndCleansUp() async throws {
        let url = temporarySnapshot(), source = temporarySnapshot()
        try Data("original".utf8).write(to: source)
        let queue = DownloadQueue(maxConcurrentFiles: 1, snapshotURL: url)
        queue.restore(scope: "alice") { _ in XCTFail() }
        let gate = Gate()
        for id in ["1","2","3"] { addVolume(id, to: queue, source: source, gate: gate) }
        await waitUntil { queue.pendingIntakes.count == 3 }
        XCTAssertEqual(queue.pendingIntakes.count, 3)
        XCTAssertEqual(queue.runningCount, 0)
        XCTAssertFalse(queue.enqueue(id: "2", kind: .wenkuVolume, lane: .file, title: "", subtitle: "") { _ in })
        queue.deferIntakes()
        queue.decide(["1", "2"], .repair)
        XCTAssertEqual(queue.items.filter { $0.detailText == "正在入库" }.count, 1)
        XCTAssertEqual(queue.pendingIntakes.map(\.id), ["3"])
        queue.cancel(id: "3")
        gate.open()
        await waitUntil { queue.activeCount == 0 }
        XCTAssertEqual(queue.items.filter { $0.status == .completed }.count, 2)
        XCTAssertEqual(queue.items.first { $0.id == "3" }?.status, .cancelled)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: url.appendingPathExtension("intake").path), [])
    }

    func testPendingIntakeRestoresExactBytesAndClearsOnAccountChange() async throws {
        let url = temporarySnapshot(), source = temporarySnapshot(), copy = temporarySnapshot()
        let data = Data("pending EPUB".utf8)
        try data.write(to: source)
        let first = DownloadQueue(snapshotURL: url)
        first.restore(scope: "alice") { _ in XCTFail() }
        addVolume("a", to: first, source: source)
        await waitUntil { first.pendingIntakes.count == 1 }
        first.deferIntakes()
        first.setPaused(true)
        try FileManager.default.removeItem(at: source)
        let next = DownloadQueue(snapshotURL: url)
        next.restore(scope: "alice") { _ in self.addVolume("a", to: next, source: source) }
        await waitUntil { next.pendingIntakes.count == 1 }
        XCTAssertTrue(next.deferred("a"))
        XCTAssertTrue(next.isPaused)
        XCTAssertTrue(try next.restoreFile(id: "a", to: copy))
        XCTAssertEqual(try Data(contentsOf: copy), data)
        next.syncAccountScope("bob")
        await waitUntil { next.stagedSummary("a") == nil }
        XCTAssertTrue(next.items.isEmpty)
        XCTAssertFalse(try next.restoreFile(id: "a", to: copy))
        first.cancelAllActive()
        await waitUntil { first.activeCount == 0 }
    }

    func testRelaunchRestoresRealOrderPauseAndExcludesCancellations() async {
        let url = temporarySnapshot()
        let first = DownloadQueue(snapshotURL: url)
        first.restore(scope: "alice") { _ in XCTFail() }
        first.setPaused(true)
        for id in ["a","b","c"] { addFile(id, to: first) }
        first.move(first.items[0], by: nil)
        first.cancel(id: "b")
        let next = DownloadQueue(maxConcurrentFiles: 1, snapshotURL: url)
        var started: [String] = []
        next.restore(scope: "alice") { request in
            guard case .web(let book, .original, nil, nil) = request else { return XCTFail() }
            addFile(book.id, to: next) { _ in started.append(book.id) }
        }
        next.restore(scope: "alice") { _ in XCTFail("重复恢复") }
        XCTAssertTrue(next.isPaused)
        XCTAssertEqual(next.runningCount, 0)
        XCTAssertEqual(next.waiting(in: .file).map(\.id), ["c", "a"])
        next.setPaused(false)
        await waitUntil { next.activeCount == 0 }
        XCTAssertEqual(started, ["c", "a"])
        DownloadQueue(snapshotURL: url).restore(scope: "alice") { _ in XCTFail("完成项不应恢复") }
    }

    func testInterruptedJobPrecedesWaitingAndFailureRequiresExplicitRetry() async throws {
        let url = temporarySnapshot()
        let first = DownloadQueue(maxConcurrentFiles: 1, snapshotURL: url)
        first.restore(scope: "alice") { _ in XCTFail() }
        addFile("failed", to: first) { _ in
            throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "文件损坏"])
        }
        await waitUntil { first.failedCount == 1 }
        let gate = Gate()
        addFile("running", to: first) { _ in await gate.wait() }
        addFile("waiting", to: first)
        // 两个模拟进程分开写，避免旧任务退出时覆盖新快照。
        let copy = temporarySnapshot()
        try FileManager.default.copyItem(at: url, to: copy)
        first.cancelAllActive()
        gate.open()
        await waitUntil { first.runningCount == 0 }
        let next = DownloadQueue(maxConcurrentFiles: 1, snapshotURL: copy)
        var started: [String] = []
        next.restore(scope: "alice") { request in
            guard case .web(let book, _, _, _) = request else { return XCTFail() }
            addFile(book.id, to: next) { _ in started.append(book.id) }
        }
        XCTAssertEqual(next.failedItems.first?.detailText, "文件损坏")
        await waitUntil { next.activeCount == 0 }
        XCTAssertEqual(started, ["running", "waiting"])
        XCTAssertTrue(next.retry(id: "failed"))
        await waitUntil { next.activeCount == 0 }
        XCTAssertEqual(started.last, "failed")
    }

    func testRelaunchRejectsOtherAccountAndDamagedSnapshot() throws {
        let url = temporarySnapshot()
        let first = DownloadQueue(snapshotURL: url)
        first.restore(scope: "alice") { _ in XCTFail() }
        first.setPaused(true)
        addFile("private", to: first)
        let next = DownloadQueue(snapshotURL: url)
        next.restore(scope: "bob") { _ in XCTFail("跨账号") }
        XCTAssertFalse(next.isPaused)
        XCTAssertTrue(next.items.isEmpty)
        try Data("broken".utf8).write(to: url)
        let damaged = DownloadQueue(snapshotURL: url)
        damaged.restore(scope: "bob") { _ in XCTFail() }
        XCTAssertNotNil(damaged.recoveryNotice)
        XCTAssertTrue(damaged.items.isEmpty)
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

    func testPauseOrderAndSeparateLanes() async {
        let queue = DownloadQueue(maxConcurrentFiles: 1)
        let gate = Gate()
        queue.setPaused(true)
        for id in ["A", "B", "C", "D"] {
            queue.enqueue(id: id, kind: id == "D" ? .offlineChapters : .webNovel,
                          lane: id == "D" ? .offlineChapters : .file, title: id, subtitle: "") { _ in await gate.wait() }
        }
        XCTAssertEqual(queue.runningCount, 0)
        let c = queue.waiting(in: .file)[2]
        queue.move(c, by: nil)
        queue.move(c, by: 1)
        XCTAssertEqual(queue.waiting(in: .file).map(\.id), ["A", "C", "B"])
        queue.move(c, by: -1)
        queue.setPaused(false)
        XCTAssertEqual(Set(queue.items.filter { $0.status == .running }.map(\.id)), ["C", "D"])
        queue.setPaused(true)
        gate.open()
        await waitUntil { queue.runningCount == 0 }
        XCTAssertEqual(queue.queuedCount, 2)
        queue.setPaused(false)
        await waitUntil { queue.activeCount == 0 }
        XCTAssertEqual(queue.completedItems.count, 4)
    }

    func testBulkCancelAndRetryAfterCleanup() async {
        let queue = DownloadQueue(maxConcurrentFiles: 1)
        let gate = Gate()
        var starts: [String] = []
        var queuedCancellations = 0
        for id in ["A", "B", "C"] {
            queue.enqueue(id: id, kind: .webNovel, lane: .file, title: id, subtitle: "",
                          onCancelWhileQueued: { queuedCancellations += 1 }) { _ in
                starts.append(id)
                await gate.wait()
                try Task.checkCancellation()
            }
        }
        await waitUntil { starts == ["A"] }
        queue.cancel(ids: ["A", "B"])
        XCTAssertFalse(queue.retry(id: "A"))
        XCTAssertEqual(queuedCancellations, 1)
        XCTAssertEqual(queue.queuedCount, 1)
        gate.open()
        await waitUntil { queue.activeCount == 0 }
        XCTAssertEqual(starts, ["A", "C"])
        XCTAssertTrue(queue.retry(id: "A"))
        await waitUntil { queue.activeCount == 0 }
        XCTAssertEqual(starts, ["A", "C", "A"])
    }

    func testLateProgressCannotOverwriteRetry() async {
        let queue = DownloadQueue()
        var stale: DownloadQueue.ProgressReporter?
        let gate = Gate()
        queue.enqueue(id: "A", kind: .webNovel, lane: .file, title: "A", subtitle: "") { report in
            if stale == nil {
                stale = report
                throw CancellationError()
            }
            report(0.6, "新任务")
            await gate.wait()
        }
        await waitUntil { queue.activeCount == 0 }
        XCTAssertTrue(queue.retry(id: "A"))
        await waitUntil { queue.items.first?.fraction == 0.6 }
        stale?(0.1, "旧任务")
        XCTAssertEqual(queue.items.first?.detailText, "新任务")
        gate.open()
        await waitUntil { queue.activeCount == 0 }
    }

    func testRetrySelectionAppendsBehindExistingWorkInDisplayOrder() {
        let queue = DownloadQueue()
        queue.setPaused(true)
        for id in ["A", "B", "C"] {
            queue.enqueue(id: id, kind: .webNovel, lane: .file, title: id, subtitle: "") { _ in }
        }
        queue.cancel(ids: ["A", "B"])
        queue.retry(ids: ["B", "A", "B", "C"])
        XCTAssertEqual(queue.waiting(in: .file).map(\.id), ["C", "B", "A"])
        XCTAssertEqual(queue.runningCount, 0)
        queue.cancelAllActive()
        XCTAssertEqual(queue.activeCount, 0)
    }
}
