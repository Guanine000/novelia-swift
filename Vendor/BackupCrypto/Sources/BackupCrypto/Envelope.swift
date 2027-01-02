// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation
import CArgon2

/// 仅用于小型配置。版本固定 KDF 参数，不允许外部文件指定内存或迭代次数。
public enum BackupEnvelope {
    public enum Failure: Error { case invalid, derivation }
    private static let magic = Data("Novelia.Service.v1".utf8)
    private static let headerSize = magic.count + 16 + 12 + 32 + 16
    public static let limit = 128 * 1024

    static func derive(_ password: String, salt: Data) throws -> Data {
        var bytes = Data(password.precomposedStringWithCanonicalMapping.utf8)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        guard salt.count == 16, (1...1024).contains(bytes.count) else { throw Failure.invalid }
        var key = Data(count: 32)
        let status = bytes.withUnsafeBytes { p in salt.withUnsafeBytes { s in key.withUnsafeMutableBytes { k in
            argon2id_hash_raw(3, 65536, 4, p.baseAddress, p.count, s.baseAddress, s.count, k.baseAddress, k.count)
        }}}
        guard status == 0 else { throw Failure.derivation }
        return key
    }

    private static func box(_ bytes: Data, key: Data, context: Data) throws -> Data {
        guard key.count == 32, let result = try AES.GCM.seal(bytes, using: SymmetricKey(data: key),
            authenticating: context).combined else { throw Failure.invalid }
        return result
    }

    /// 头部含版本、盐及用密码保护的随机数据密钥。整段头部绑定到正文，防止拼接不同文件。
    public static func create(_ bytes: Data, password: String) throws -> (file: Data, key: Data) {
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let prefix = magic + salt
        let header = prefix + (try box(key, key: derive(password, salt: salt), context: prefix))
        return (try seal(bytes, header: header, key: key), key)
    }

    private static func seal(_ data: Data, header: Data, key: Data) throws -> Data {
        guard data.count + headerSize + 28 <= limit else { throw Failure.invalid }
        return header + (try box(data, key: key, context: header))
    }

    public static func scope(_ file: Data) throws -> String {
        guard file.starts(with: magic), (headerSize+28...limit).contains(file.count) else { throw Failure.invalid }
        return Data(SHA256.hash(data: file.prefix(headerSize))).base64EncodedString()
    }

    public static func unlock(_ file: Data, password: String) throws -> (data: Data, key: Data) {
        _ = try scope(file)
        let prefix = file.prefix(magic.count + 16)
        let kek = try derive(password, salt: Data(prefix.suffix(16)))
        let key = try AES.GCM.open(AES.GCM.SealedBox(combined: file.prefix(headerSize).dropFirst(prefix.count)),
                                   using: SymmetricKey(data: kek), authenticating: prefix)
        return (try open(file, key: key), key)
    }

    public static func open(_ file: Data, key: Data) throws -> Data {
        _ = try scope(file)
        guard key.count == 32 else { throw Failure.invalid }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: file.dropFirst(headerSize)),
                                using: SymmetricKey(data: key), authenticating: file.prefix(headerSize))
    }

    public static func replace(_ file: Data, key: Data, data: Data) throws -> Data {
        _ = try open(file, key: key)
        return try seal(data, header: Data(file.prefix(headerSize)), key: key)
    }
}
