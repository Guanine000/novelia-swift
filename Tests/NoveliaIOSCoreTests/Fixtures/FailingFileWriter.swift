// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(NoveliaIOSCore)
@testable import NoveliaIOSCore
#endif

/// 仅在索引的后台串行队列阻塞。故障配置不可变，锁只保护跨队列共用的写入序号。
final class FailingFileWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var writes = 0
    private let failWrites: Set<Int>
    private let pauseOnWrite: Int?
    let gate = ControlledFileOperation()

    init(failWrites: Set<Int> = [], pauseOnWrite: Int? = nil) {
        self.failWrites = failWrites
        self.pauseOnWrite = pauseOnWrite
    }

    func makeWriter() -> LocalLibraryIndexWriter {
        LocalLibraryIndexWriter { [self] data, url in
            precondition(!Thread.isMainThread, "index write must leave the main thread")
            let current = lock.withLock { writes += 1; return writes }
            if pauseOnWrite == current { gate.hold() }
            if failWrites.contains(current) { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        }
    }
}
