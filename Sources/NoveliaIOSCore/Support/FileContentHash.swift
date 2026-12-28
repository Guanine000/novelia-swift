import Foundation
import CryptoKit

/// 书库、阅读与同步共用的文件哈希工具；不依赖同步 UI，分块读取避免一次加载整本书。
enum FileContentHash {
    private static let cacheLock = NSLock()
    private static var hashCache: [String: String] = [:]
    private static var hashCacheOrder: [String] = []
    private static let maxCachedHashes = 128

    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            digest.update(data: data)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 带进程内短缓存的文件 SHA-256（用于进书与重复打开加速）。
    /// 缓存键包含路径、设备号、inode、字节大小与纳秒级修改时间，原子替换或原地改写都会失效；
    /// 同步、备份与更新校验仍使用无缓存的 `sha256(_:)`。
    static func cachedSHA256(_ url: URL) throws -> String {
        let cacheKey = exactStatIdentity(of: url)
        if let cacheKey {
            cacheLock.lock()
            let hit = hashCache[cacheKey]
            cacheLock.unlock()
            if let hit { return hit }
        }
        let digest = try sha256(url)
        if let cacheKey {
            cacheLock.lock()
            if hashCache[cacheKey] == nil {
                hashCacheOrder.append(cacheKey)
                if hashCacheOrder.count > maxCachedHashes {
                    let evicted = hashCacheOrder.removeFirst()
                    hashCache.removeValue(forKey: evicted)
                }
            }
            hashCache[cacheKey] = digest
            cacheLock.unlock()
        }
        return digest
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 哈希缓存的键：路径、大小与修改时间，任一变化都重新计算。读取失败时返回 nil，不使用缓存。
    /// 直接读取文件属性；`URL.resourceValues` 会在同一个 URL 实例上缓存旧值。
    static func identity(of url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return "\(url.path)|\(size.int64Value)|\(modified.timeIntervalSince1970)"
    }

    private static func exactStatIdentity(of url: URL) -> String? {
        guard url.isFileURL else { return nil }
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return "\(url.path)|\(st.st_dev)|\(st.st_ino)|\(st.st_size)|\(st.st_mtimespec.tv_sec)|\(st.st_mtimespec.tv_nsec)"
    }
}

#if targetEnvironment(macCatalyst)
/// Mac Catalyst 临时签名（ad-hoc）构建缺少 Data Protection Keychain 权限（errSecMissingEntitlement / -34018）。
/// 仅在系统 Keychain 不可用时回落到当前用户私有目录（0700 目录 / 0600 文件）；正式签名构建仍优先使用系统 Keychain。
public enum MacCatalystLocalKeychainFallback {
    private static let lock = NSLock()

    private static func directoryURL() -> URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return appSupport.appendingPathComponent("NoveliaLocalVault", isDirectory: true)
    }

    private static func fileURL(service: String, account: String) -> URL? {
        guard let dir = directoryURL() else { return nil }
        let key = FileContentHash.sha256(Data("\(service)\0\(account)".utf8))
        return dir.appendingPathComponent(key + ".bin", isDirectory: false)
    }

    public static func read(service: String, account: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let url = fileURL(service: service, account: account) else { return nil }
        return try? Data(contentsOf: url)
    }

    @discardableResult
    public static func save(_ data: Data, service: String, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let dir = directoryURL(), let url = fileURL(service: service, account: account) else {
            return false
        }
        do {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    public static func delete(service: String, account: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let url = fileURL(service: service, account: account) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
#endif
