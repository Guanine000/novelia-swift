// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 每次交错使用独立的一对信号。AsyncStream 缓冲先到的信号，等待任务取消时也能退出。
final class ControlledRequest: Sendable {
    enum Timeout: Error, Equatable { case entry, release }

    private let entered = AsyncStream<Void>.makeStream()
    private let released = AsyncStream<Void>.makeStream()
    private let timeout: Duration

    init(timeout: Duration = .seconds(10)) { self.timeout = timeout }

    func hold() async throws {
        entered.continuation.yield(())
        entered.continuation.finish()
        try await Self.wait(released.stream, phase: .release, timeout: timeout)
    }

    func waitForRequest() async throws {
        try await Self.wait(entered.stream, phase: .entry, timeout: timeout)
    }

    func release() {
        released.continuation.yield(())
        released.continuation.finish()
    }

    fileprivate static func wait(_ signal: AsyncStream<Void>, phase: Timeout, timeout: Duration) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                for await _ in signal { return }
                try Task.checkCancellation()
                preconditionFailure("同一请求信号只能消费一次")
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw phase
            }
            try await group.next()
            try Task.checkCancellation()
        }
    }
}

/// 文件复制、索引写入和哈希计算的同步回调不能 await。只有后台工作线程等待信号量，
/// 测试的主线程仍以异步方式等待进入，避免双方争用主线程。
final class ControlledFileOperation: Sendable {
    private let entered = AsyncStream<Void>.makeStream()
    private let resume = DispatchSemaphore(value: 0)

    func hold() {
        precondition(!Thread.isMainThread)
        entered.continuation.yield(())
        entered.continuation.finish()
        guard resume.wait(timeout: .now() + 10) == .success else {
            fatalError("等待放行文件操作超时")
        }
    }

    func waitForEntry() async throws {
        try await ControlledRequest.wait(entered.stream, phase: .entry, timeout: .seconds(10))
    }

    func release() { resume.signal() }
}
