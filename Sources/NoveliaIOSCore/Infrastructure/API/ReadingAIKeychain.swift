// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Security

/// 专用服务名与接口作用域隔离，绝不复用 Novelia 登录或朗读的旧密钥身份。
@MainActor
final class ReadingAIKeychain: ReadingAIKeyStoring {
    private let service: String
    init(service: String = "cc.novelia.ios.reading-ai.v1") { self.service = service }
    private func account(for scope: String) -> String {
        FileContentHash.sha256(Data(scope.utf8))
    }
    private func query(_ scope: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account(for: scope), kSecAttrSynchronizable as String: false]
    }
    func read(scope: String) throws -> String? {
        var query = self.query(scope)
        query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecSuccess, let data = value as? Data, let key = String(data: data, encoding: .utf8) {
            return key
        }
#if targetEnvironment(macCatalyst)
        if status == errSecItemNotFound || status == errSecMissingEntitlement || status == errSecNotAvailable {
            guard let data = MacCatalystLocalKeychainFallback.read(service: service, account: account(for: scope)) else {
                return nil
            }
            guard let key = String(data: data, encoding: .utf8) else { throw ReadingAIError.credentialStorage }
            return key
        }
#else
        if status == errSecItemNotFound { return nil }
#endif
        throw ReadingAIError.credentialStorage
    }
    func write(_ key: String?, scope: String) throws {
        let query = self.query(scope)
        let acct = account(for: scope)
        guard let key else {
            let status = SecItemDelete(query as CFDictionary)
#if targetEnvironment(macCatalyst)
            MacCatalystLocalKeychainFallback.delete(service: service, account: acct)
            guard status == errSecSuccess || status == errSecItemNotFound
                || status == errSecMissingEntitlement || status == errSecNotAvailable else {
                throw ReadingAIError.credentialStorage
            }
#else
            guard status == errSecSuccess || status == errSecItemNotFound else { throw ReadingAIError.credentialStorage }
#endif
            return
        }
        let data = Data(key.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var added = query
            added[kSecValueData as String] = data
            added[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(added as CFDictionary, nil)
            if addStatus == errSecSuccess {
#if targetEnvironment(macCatalyst)
                MacCatalystLocalKeychainFallback.delete(service: service, account: acct)
#endif
                return
            }
#if targetEnvironment(macCatalyst)
            if (addStatus == errSecMissingEntitlement || addStatus == errSecNotAvailable),
               MacCatalystLocalKeychainFallback.save(data, service: service, account: acct) {
                return
            }
#endif
            throw ReadingAIError.credentialStorage
        } else if status == errSecSuccess {
#if targetEnvironment(macCatalyst)
            MacCatalystLocalKeychainFallback.delete(service: service, account: acct)
#endif
        } else {
#if targetEnvironment(macCatalyst)
            if (status == errSecMissingEntitlement || status == errSecNotAvailable),
               MacCatalystLocalKeychainFallback.save(data, service: service, account: acct) {
                return
            }
#endif
            throw ReadingAIError.credentialStorage
        }
    }
}
