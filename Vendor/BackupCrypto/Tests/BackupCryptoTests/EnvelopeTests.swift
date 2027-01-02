// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import BackupCrypto

final class EnvelopeTests: XCTestCase {
    func testInteroperability() throws {
        // 独立使用 Node crypto.argon2Sync 的相同输入及 RFC 9106 第二组参数生成。
        let key = try BackupEnvelope.derive("password", salt: Data("0123456789abcdef".utf8))
        XCTAssertEqual(key.map { String(format: "%02x", $0) }.joined(),
                       "b8a64b68dea6b88ca8c8862be706aac37cbecda0db7bd68b48f8fa2e7feb6f3e")
    }

    func testPasswordRotation() throws {
        let payload = Data("test payload".utf8)
        let old = try BackupEnvelope.create(payload, password: "previous test passphrase")
        let new = try BackupEnvelope.create(payload, password: "different test passphrase")
        XCTAssertNotEqual(try BackupEnvelope.scope(old.file), try BackupEnvelope.scope(new.file))
        XCTAssertThrowsError(try BackupEnvelope.open(new.file, key: old.key))
        XCTAssertThrowsError(try BackupEnvelope.unlock(new.file, password: "previous test passphrase"))
        XCTAssertEqual(try BackupEnvelope.unlock(new.file, password: "different test passphrase").data, payload)
    }

    func testAuthenticatedUpdates() throws {
        let p = "演示用恢复密码仅作测试", data = Data("fixture-secret".utf8)
        let (f, key) = try BackupEnvelope.create(data, password: p)
        XCTAssertNil(f.range(of: data))
        XCTAssertThrowsError(try BackupEnvelope.unlock(f, password: p+"!"))
        XCTAssertThrowsError(try BackupEnvelope.open(Data(repeating: 0, count: BackupEnvelope.limit+1), key: key))
        let g = try BackupEnvelope.replace(f, key: key, data: data)
        XCTAssertNotEqual(f,g)
        XCTAssertEqual(try BackupEnvelope.unlock(g, password:p).data, data)
        for index in [0,20,42,85,g.count-1] {
            var changed = g
            changed[index] ^= 1
            XCTAssertThrowsError(try BackupEnvelope.open(changed, key:key))
        }
        XCTAssertThrowsError(try BackupEnvelope.open(Data(g.dropLast()), key:key))
    }
}
