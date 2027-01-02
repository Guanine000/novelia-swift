@preconcurrency import Darwin
import Foundation
import os
import Testing
@testable import YueduCoreText

/// A layout thread lives as long as its executor has work: a chapter laid out and kept (a
/// book scrolled through keeps hundreds) holds no thread, and the next step starts one.
///
/// These tests follow threads by id. Counting them would count those of other tests.
@Suite("Layout stack threads", .serialized)
struct LayoutStackThreadTests {

    @Test func idleExecutorsHoldNoThread() async throws {
        let workers = (0..<200).map { _ in Worker() }
        var threads: Set<UInt64> = []
        for worker in workers { threads.insert(await worker.threadID()) }

        var left = threads.count
        _ = try await Self.poll {
            left = try Self.liveThreads().intersection(threads).count
            return left == 0
        }
        try #require(left == 0, "left of \(threads.count) idle threads")
        // Idle, not released: the next step has a thread again, a new one.
        for worker in workers { #expect(!threads.contains(await worker.threadID())) }
    }

    /// Producers hand over bursts of jobs, each the moment the burst before it has run: the
    /// jobs of one meet a thread that is ending, those of several meet each other too. Every
    /// job runs, alone, after the ones its producer enqueued before it. Between waves the
    /// thread is gone, so each wave starts one.
    @Test(arguments: [1, 4]) func jobsMeetingAnEndingThreadRunOnceAloneInOrder(producers: Int) async throws {
        let waves = 3
        let rounds = 1_000 / producers
        let log = JobLog(producers: producers)
        for _ in 0..<waves {
            let stalled = await withTaskGroup(of: Bool.self) { group in
                for producer in 0..<producers {
                    group.addTask {
                        var sent = log.finished(producer)
                        for round in 0..<rounds {
                            for _ in 0...(round % 3) {
                                let index = sent
                                // Enqueued here, in this order: a task isolated to a global
                                // actor goes straight to the actor's executor.
                                Task { @JobActor in log.run(index, of: producer) }
                                sent += 1
                            }
                            // A lost job never runs, so awaiting it would not end.
                            guard await Self.poll({ log.finished(producer) == sent }) else { return true }
                        }
                        return false
                    }
                }
                return await group.contains(true)
            }
            try #require(!stalled, "a job was enqueued and never ran")
            try #require(await Self.poll { try Self.liveThreads().isDisjoint(with: log.seen.threads) },
                         "a thread with no job left has not ended")
        }

        let seen = log.seen
        #expect(seen.overlaps == 0)
        #expect(seen.disorders == 0)
        #expect(seen.threads.count >= waves)
    }

    /// An executor goes with the actor that owns it, whose last work still runs.
    @Test func anExecutorGoesWithItsOwner() async throws {
        weak var released: LayoutStackExecutor?
        let thread: UInt64
        do {
            let worker = Worker()
            released = worker.executor
            thread = await worker.threadID()
        }
        #expect(try await Self.poll { try released == nil && !Self.liveThreads().contains(thread) })
    }

    /// A thread starts at one priority and takes its job's, whatever the thread before it ran at.
    @Test func eachJobRunsAtItsOwnPriority() async {
        let worker = Worker()
        let expected: [(TaskPriority, qos_class_t)] = [
            (.utility, QOS_CLASS_UTILITY), (.utility, QOS_CLASS_UTILITY),
            (.userInitiated, QOS_CLASS_USER_INITIATED), (.medium, QOS_CLASS_DEFAULT),
            (.medium, QOS_CLASS_DEFAULT)
        ]
        for (priority, qos) in expected {
            // Awaiting the task itself would raise it to this test's priority.
            let ran: qos_class_t = await withCheckedContinuation { continuation in
                Task.detached(priority: priority) { continuation.resume(returning: await worker.qosClass()) }
            }
            #expect(ran == qos, "a job of priority \(priority)")
        }
    }

    /// Whether `condition` came true. The bound is for a test that fails.
    private static func poll(_ condition: () throws -> Bool) async rethrows -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while try !condition() {
            guard ContinuousClock.now < deadline else { return false }
            await Task.yield()
        }
        return true
    }

    private static func liveThreads() throws -> Set<UInt64> {
        var list: thread_act_array_t?
        var count = mach_msg_type_number_t()
        let listed = task_threads(mach_task_self_, &list, &count)
        try #require(listed == KERN_SUCCESS)
        let threads = try #require(list)
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threads)),
                          vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        }
        var ids: Set<UInt64> = []
        for index in 0..<Int(count) {
            defer { mach_port_deallocate(mach_task_self_, threads[index]) }
            var info = thread_identifier_info_data_t()
            let words = MemoryLayout<thread_identifier_info_data_t>.size / MemoryLayout<integer_t>.size
            var size = mach_msg_type_number_t(words)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: words) {
                    thread_info(threads[index], thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &size)
                }
            }
            // A thread that ended since the list was made has no id to give.
            if result == KERN_SUCCESS { ids.insert(info.thread_id) }
        }
        return ids
    }

    fileprivate static func currentThreadID() -> UInt64 {
        var id: UInt64 = 0
        pthread_threadid_np(nil, &id)
        return id
    }
}

/// An actor on an executor of its own, as a layout owner is.
private actor Worker {
    nonisolated let executor = LayoutStackExecutor()

    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    deinit { executor.stop() }

    func threadID() -> UInt64 { LayoutStackThreadTests.currentThreadID() }

    func qosClass() -> qos_class_t { qos_class_self() }
}

/// `Worker` as a global actor, whose isolated tasks are enqueued where they are created.
@globalActor private actor JobActor {
    static let shared = JobActor()
    private let executor = LayoutStackExecutor()

    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }
}

/// What the jobs of `jobsMeetingAnEndingThreadRunOnceAloneInOrder` saw. It takes no job's word
/// for running alone: the executor under test is what would make that so.
private final class JobLog: Sendable {
    struct Seen {
        var overlaps = 0
        var disorders = 0
        var threads: Set<UInt64> = []
        fileprivate var running = false
        fileprivate var finished: [Int]
    }

    private let state: OSAllocatedUnfairLock<Seen>

    init(producers: Int) {
        state = OSAllocatedUnfairLock(initialState: Seen(finished: Array(repeating: 0, count: producers)))
    }

    var seen: Seen { state.withLock { $0 } }

    func finished(_ producer: Int) -> Int { state.withLock { $0.finished[producer] } }

    func run(_ index: Int, of producer: Int) {
        let thread = LayoutStackThreadTests.currentThreadID()
        state.withLock {
            if $0.running { $0.overlaps += 1 }
            $0.running = true
            if $0.finished[producer] != index { $0.disorders += 1 }
            $0.threads.insert(thread)
        }
        // Between the two, a job on another thread would find this one running.
        sched_yield()
        state.withLock {
            $0.running = false
            $0.finished[producer] += 1
        }
    }
}
