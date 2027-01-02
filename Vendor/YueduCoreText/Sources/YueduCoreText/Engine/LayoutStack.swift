import Foundation

// Novelia 的 iOS 15 兼容修改：替代 iOS 16+ 的 OSAllocatedUnfairLock，
// 锁内只读写任务队列与线程标记，不在持锁期间启动线程或执行任务。
private final class LayoutStackQueueLock<State>: @unchecked Sendable {
    private let lock = NSLock()
    private var state: State

    init(initialState: State) {
        self.state = initialState
    }

    func withLock<R>(_ body: (inout State) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }
}

/// Where the engine lays out: threads whose stack holds a chapter nested as deeply as
/// `HTMLNestingLimit.maximumDepth` lets markup reach.
///
/// Styling, the box tree and layout recurse once per level of a chapter's markup, and in a
/// release build a level costs tens of KB of stack: an unclosed `<font>` per paragraph
/// measured 33 KB a level. A Swift concurrency thread has 512 KB, so about twelve such
/// levels overflowed it, and markup that never closes an element nests one level deeper per
/// paragraph. These threads have 8 MB; the nesting limit bounds what they have to hold.
///
/// A task that awaits work here keeps its cancellation and its task-local values: the work
/// runs as that task's own job on an executor of this kind, not on a thread the task waits
/// for. The engine's asynchronous entry points and its layout owners already run here;
/// `run(_:_:)` is for its synchronous ones.
public enum LayoutStack {
    /// The stack each layout thread gets.
    static let stackSize = 8 << 20

    /// Runs `body` on `input` on a layout thread of its own and hands the result back to
    /// the caller. `input` moves to that thread: what the result keeps of it comes back with
    /// the result.
    ///
    /// For the synchronous entry points that lay a chapter out: `HTMLLayoutDocument`'s
    /// initializer and `prepareContinuous`, a `BrowserViewportLayoutOwner`'s creation,
    /// `BrowserChapterDocument(input:)` and `evaluate(configuration:)`. Called anywhere
    /// else, they recurse on the caller's stack.
    public static func run<Input, Output>(
        _ input: sending Input, _ body: sending (sending Input) throws -> sending Output
    ) async throws -> sending Output {
        try await LayoutStackWorker().run(input, body)
    }

    /// `run(_:_:)` for work that cannot fail, such as painting a laid-out chapter
    /// (`BrowserContinuousLayout.makeDocument`).
    public static func perform<Input, Output>(
        _ input: sending Input, _ body: sending (sending Input) -> sending Output
    ) async -> sending Output {
        await LayoutStackWorker().perform(input, body)
    }
}

/// An actor whose work runs on a layout thread of its own (`LayoutStack`).
actor LayoutStackWorker {
    private let executor = LayoutStackExecutor()

    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    deinit { executor.stop() }

    func run<Input, Output>(
        _ input: sending Input, _ body: sending (sending Input) throws -> sending Output
    ) throws -> sending Output {
        try body(input)
    }

    func perform<Input, Output>(
        _ input: sending Input, _ body: sending (sending Input) -> sending Output
    ) -> sending Output {
        body(input)
    }
}

/// Layout threads as a serial executor: an actor that names it as its executor runs on them.
///
/// The jobs enqueued run one at a time, in order, each at its own priority. A job that finds
/// no thread at work starts one, which ends when it finds no job left. An executor lives as
/// long as the actor that owns it, and a host keeps one for every chapter of a book it has
/// scrolled through: a thread waiting in each would hold memory, and once the system has none
/// left to give, `Thread.start()` reports nothing and the job never runs.
///
/// The actor that owns the executor calls `stop()` from its `deinit`; no job of that actor
/// can arrive after.
final class LayoutStackExecutor: SerialExecutor {
    private struct Queue {
        var jobs: [UnownedJob] = []
        /// A thread is at work, or about to start: it runs whatever is enqueued.
        var hasThread = false
    }

    private let stackSize: Int
    private let queue = LayoutStackQueueLock(initialState: Queue())

    init(stackSize: Int = LayoutStack.stackSize) {
        self.stackSize = stackSize
    }

    // Novelia 的 iOS 15 兼容修改：显式实现 UnownedJob 入口与 asUnownedSerialExecutor()，
    // 并在 iOS 17+ 保留按任务优先级调整 QoS 的行为。
    func enqueue(_ job: UnownedJob) {
        let starts = queue.withLock { queue in
            queue.jobs.append(job)
            defer { queue.hasThread = true }
            return !queue.hasThread
        }
        if starts {
            // The thread holds the executor until it ends.
            let thread = Thread { [self] in drain() }
            thread.name = "YueduCoreText.layout"
            thread.stackSize = stackSize
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    func asUnownedSerialExecutor() -> UnownedSerialExecutor {
        UnownedSerialExecutor(ordinary: self)
    }

    /// The owner is going. The jobs enqueued before still run, and their thread ends after
    /// them as it does whenever none is left, so there is nothing to do.
    func stop() {}

    private func drain() {
        var runningClass = QOS_CLASS_USER_INITIATED
        while let job = nextJob() {
            if #available(iOS 17.0, macOS 14.0, *) {
                // A chapter a host lays out ahead of the reader asks for less than the one on
                // screen; on the shared concurrency threads its priority said so.
                let jobClass = Self.qosClass(for: job.priority)
                if jobClass != runningClass, pthread_set_qos_class_self_np(jobClass, 0) == 0 {
                    runningClass = jobClass
                }
            }
            job.runSynchronously(on: asUnownedSerialExecutor())
        }
    }

    /// The next job, or nil when none is left. The thread given nil runs no more jobs, and
    /// the one enqueued next starts another: finding the queue empty and giving up the thread
    /// are one step under the lock, or a job enqueued between them would wait for a thread
    /// that has gone.
    private func nextJob() -> UnownedJob? {
        queue.withLock { queue in
            guard !queue.jobs.isEmpty else {
                queue.hasThread = false
                return nil
            }
            return queue.jobs.removeFirst()
        }
    }

    @available(iOS 17.0, macOS 14.0, *)
    private static func qosClass(for priority: JobPriority) -> qos_class_t {
        switch priority.rawValue {
        case 0: QOS_CLASS_DEFAULT
        case TaskPriority.userInitiated.rawValue...: QOS_CLASS_USER_INITIATED
        case TaskPriority.medium.rawValue...: QOS_CLASS_DEFAULT
        case TaskPriority.utility.rawValue...: QOS_CLASS_UTILITY
        default: QOS_CLASS_BACKGROUND
        }
    }
}
