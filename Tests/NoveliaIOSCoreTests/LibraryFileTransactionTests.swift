// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import NoveliaIOSCore

@MainActor
final class LibraryFileTransactionTests: XCTestCase {
    private let bytes = Data("EPUB".utf8)

    func testSameNameAndRepairedCopyCommitIndependently() throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let first = try LibraryFileTransaction(directory: library.directory, filename: "book.epub")
        defer { first.finish() }
        let second = try LibraryFileTransaction(directory: library.directory, filename: "book.epub")
        defer { second.finish() }
        XCTAssertNotEqual(first.downloadURL, second.downloadURL)
        try bytes.write(to: first.downloadURL)
        let repaired = second.downloadURL.deletingLastPathComponent().appendingPathComponent("fixed.epub")
        try Data("fixed".utf8).write(to: repaired)
        let old = try first.install(first.downloadURL)
        let new = try second.install(repaired)
        XCTAssertEqual(old.lastPathComponent, "book.epub")
        XCTAssertEqual(new.lastPathComponent, "book-2.epub")
        second.markCommitted()
        second.finish()
        first.finish()
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertEqual(try Data(contentsOf: new), Data("fixed".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: repaired.deletingLastPathComponent().path))
    }

    func testCancellationAfterInstallRollsBack() async throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let gate = ControlledRequest()
        let task = Task { @MainActor in
            let transaction = try LibraryFileTransaction(directory: library.directory, filename: "book.txt")
            defer { transaction.finish() }
            try bytes.write(to: transaction.downloadURL)
            _ = try transaction.install(transaction.downloadURL)
            try await gate.hold()
            transaction.markCommitted()
        }
        try await gate.waitForRequest()
        task.cancel()
        do { try await task.value; XCTFail("应取消") } catch is CancellationError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.directory.path), [])
    }

    func testValidationFailureCleansOnlyStaging() throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let old = library.directory.appendingPathComponent("book.epub")
        try bytes.write(to: old)
        let transaction = try LibraryFileTransaction(directory: library.directory, filename: "book.epub")
        do {
            defer { transaction.finish() }
            try Data("invalid".utf8).write(to: transaction.downloadURL)
            throw CocoaError(.fileReadCorruptFile)
        } catch CocoaError.fileReadCorruptFile {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: transaction.downloadURL.deletingLastPathComponent().path))
        XCTAssertEqual(try Data(contentsOf: old), bytes)
    }

    func testFailedInstallDoesNotClaimDestination() throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let transaction = try LibraryFileTransaction(directory: library.directory, filename: "book.epub")
        XCTAssertThrowsError(try transaction.install(transaction.downloadURL))
        let other = library.directory.appendingPathComponent("book.epub")
        try bytes.write(to: other)
        transaction.finish()
        XCTAssertEqual(try Data(contentsOf: other), bytes)
    }

    func testIndexWriteFailurePreservesReplacementAtSamePath() async throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let transaction = try LibraryFileTransaction(directory: library.directory, filename: "book.epub")
        try bytes.write(to: transaction.downloadURL)
        let url = try transaction.install(transaction.downloadURL)
        let other = Data("other".utf8)
        try other.write(to: url, options: .atomic)
        do {
            defer { transaction.finish() }
            let writer = FailingFileWriter(failWrites: [1]).makeWriter()
            try await writer.write([url.lastPathComponent], to: library.directory.appendingPathComponent("library.json"))
            XCTFail("应写入失败")
        } catch CocoaError.fileWriteOutOfSpace {}
        XCTAssertEqual(try Data(contentsOf: url), other)
    }
}
