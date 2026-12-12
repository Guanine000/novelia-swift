// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest

final class FixtureTests: XCTestCase {
    func testIndependentLibrariesAndPreferenceDomains() throws {
        let first = try TemporaryLibrary()
        defer { first.cleanUp() }
        let second = try TemporaryLibrary()
        XCTAssertNotEqual(first.directory, second.directory)
        second.cleanUp()
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.directory.path))

        let preferences = IsolatedDefaults()
        let alice = preferences.make(), bob = preferences.make()
        let key = UUID().uuidString
        alice.set("Alice", forKey: key)
        XCTAssertNil(bob.string(forKey: key))
        bob.set("Bob", forKey: key)
        XCTAssertEqual(alice.string(forKey: key), "Alice")
        preferences.cleanUp()
        XCTAssertNil(alice.string(forKey: key))
        XCTAssertNil(bob.string(forKey: key))
    }

    func testRequestReleaseAndTimeoutAreDistinct() async throws {
        let gate = ControlledRequest()
        let task = Task { try await gate.hold() }
        try await gate.waitForRequest()
        gate.release()
        try await task.value

        // 缺少任一端时应直接报告对应阶段，避免测试进程永久等待。
        do {
            try await ControlledRequest(timeout: .zero).waitForRequest()
            XCTFail("没有请求进入")
        } catch let error as ControlledRequest.Timeout { XCTAssertEqual(error, .entry) }
        do {
            try await ControlledRequest(timeout: .zero).hold()
            XCTFail("没有放行请求")
        } catch let error as ControlledRequest.Timeout { XCTAssertEqual(error, .release) }
    }
}
