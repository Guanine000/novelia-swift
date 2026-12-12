import Foundation
import XCTest
@testable import NoveliaIOSCore

final class LocalLibraryIndexWriterTests: XCTestCase {
    private struct ThreadCheckedSnapshot: Encodable, Sendable {
        let revision: Int
        func encode(to encoder: Encoder) throws {
            // 编码本身也必须在主线程之外执行，而不只是文件写入。
            if Thread.isMainThread { throw CocoaError(.coderInvalidValue) }
            var container = encoder.singleValueContainer()
            try container.encode(revision)
        }
    }

    @MainActor
    func testEncodingAndWritingLeaveMainThread() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try await LocalLibraryIndexWriter().write(ThreadCheckedSnapshot(revision: 7), to: url)
        XCTAssertEqual(try JSONDecoder().decode(Int.self, from: Data(contentsOf: url)), 7)
    }

    func testNewerSynchronousEditWinsAfterBackgroundRefresh() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = LocalLibraryIndexWriter()
        try await writer.write(["old"], to: url)
        try writer.writeSync(["new", "edited"], to: url)
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(contentsOf: url)), ["new", "edited"])
    }

    @MainActor
    func testBackgroundCopyKeepsSourceAndDoesNotOverwriteDestination() async throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let directory = library.directory
        let source = directory.appendingPathComponent("source.epub")
        let destination = directory.appendingPathComponent("copied.epub")
        let content = Data(repeating: 42, count: 1024 * 1024)
        try content.write(to: source)
        let writer = LocalLibraryFileCopier()
        try await writer.copy(from: source, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), content)
        XCTAssertEqual(try Data(contentsOf: source), content)
        do {
            try await writer.copy(from: source, to: destination)
            XCTFail("Existing destinations must not be overwritten")
        } catch { XCTAssertEqual(try Data(contentsOf: destination), content) }
        let missing = directory.appendingPathComponent("missing")
        let failed = directory.appendingPathComponent("failed.epub")
        do {
            try await writer.copy(from: missing, to: failed)
            XCTFail("Missing source must fail")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: failed.path))
        }
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix(".copy-") })
    }

    @MainActor
    func testRepositoryPublishesOnlyAfterSuccessfulWriteAndPreservesExistingDataOnFailure() async throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let directory = library.directory
        let url = directory.appendingPathComponent("library.json")
        try JSONEncoder().encode(["old"]).write(to: url)
        let writer = FailingFileWriter(failWrites: [1]).makeWriter()
        let repository = LocalLibraryRepository<String>(url: url, writer: writer)
        var published: [String] = []
        try await repository.load { published = $0 }
        do {
            try await repository.update({ $0.append("new") }, publish: { published = $0 })
            XCTFail("expected write failure")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteOutOfSpace)
        }
        XCTAssertEqual(published, ["old"])
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(contentsOf: url)), ["old"])
        try await repository.update({ $0.append("retry") }, publish: { published = $0 })
        XCTAssertEqual(published, ["old", "retry"])
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(contentsOf: url)), published)
    }

    @MainActor
    func testCorruptIndexIsRetainedAndCanBeRetriedAfterRepair() async throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let directory = library.directory
        let url = directory.appendingPathComponent("library.json")
        let damaged = Data("broken".utf8)
        try damaged.write(to: url)
        let repository = LocalLibraryRepository<String>(url: url)
        do { try await repository.update({ $0.append("new") }, publish: { _ in XCTFail("must not publish") }); XCTFail("must reject corrupt data") }
        catch {}
        XCTAssertEqual(try Data(contentsOf: url), damaged)
        try JSONEncoder().encode(["repaired"]).write(to: url)
        var loaded: [String] = []
        try await repository.load { loaded = $0 }
        XCTAssertEqual(loaded, ["repaired"])
    }

    @MainActor
    func testConcurrentRepositoryChangesBuildOnTheLatestCommittedSnapshot() async throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let url = library.directory.appendingPathComponent("library.json")
        let writer = FailingFileWriter(pauseOnWrite: 1)
        let repository = LocalLibraryRepository<String>(url: url, writer: writer.makeWriter())
        var published: [String] = []
        // 与生产 Store 一样在主线程接收发布，第一份快照写入完成前不能对外可见。
        let first = Task { @MainActor in
            try await repository.update({ $0.append("first") }, publish: { published = $0 })
        }
        try await writer.gate.waitForEntry()
        XCTAssertTrue(published.isEmpty)
        let second = Task { @MainActor in
            try await repository.update({ $0.append("second") }, publish: { published = $0 })
        }
        writer.gate.release()
        _ = try await (first.value, second.value)
        XCTAssertEqual(published, ["first", "second"])
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(contentsOf: url)), published)
    }

    func testWriteFailurePropagatesWithoutReplacingExistingIndex() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = parent.appendingPathComponent("library.json")
        do {
            try await LocalLibraryIndexWriter().write(["book"], to: url)
            XCTFail("Missing parent must cause a write failure")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
    }
}
