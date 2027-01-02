// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import BackupCrypto

enum ServiceBackupIssue: LocalizedError {
    case invalid, missing, locked, changed, busy, storage, rollback
    var errorDescription: String? {
        switch self {
        case .invalid: "服务配置不完整或地址无效，请检查 HTTPS 地址、账号和模型。"
        case .missing: "所选密码或密钥不可用，请先保存凭据，或只选择配置。"
        case .locked: "恢复密码错误或文件已损坏。未恢复任何配置。"
        case .changed: "目录中的配置文件发生变化，请重新打开并核对。"
        case .busy: "同步或下载尚未结束，请稍后重试。"
        case .storage: "无法安全读写配置，请检查目录权限、空间及钥匙串状态。"
        case .rollback: "未能完整回退，请在 WebDAV 设置中重新核对密码。"
        }
    }
}

/// 独立于 ZIP 的白名单。WebDAV 凭据与完整地址、用户名配对，AI 密钥只随原协议的最终地址保存。
struct ServiceBackup: Codable, Sendable {
    struct DAV: Codable, Sendable {
        let address, username: String
        var password: String?
        let books, tags, fonts, backgrounds, characters, statistics, automatic: Bool
    }
    struct AI: Codable, Sendable {
        let config: ReadingAIConfiguration
        let endpoint: String
        var key: String?
    }
    var dav: DAV?
    var ai: AI?
    let date: Date

    @MainActor
    static func capture(_ web: WebDAVSyncStore, _ reader: ReadingAIStore,
                        webSelected: Bool, password: Bool, aiSelected: Bool, key: Bool) throws -> Self {
        var value = Self(date: Date())
        if webSelected {
            if password && web.password.isEmpty { throw ServiceBackupIssue.missing }
            value.dav = DAV(address: web.address.trimmingCharacters(in: .whitespacesAndNewlines),
                            username: web.username.trimmingCharacters(in: .whitespacesAndNewlines),
                            password: password ? web.password : nil, books: web.syncBooks, tags: web.syncTags,
                            fonts: web.syncFonts, backgrounds: web.syncBackgrounds, characters: web.syncCharacters,
                            statistics: web.syncStatistics, automatic: web.autoSyncEnabled)
        }
        if aiSelected {
            let config = try reader.configuration.validated()
            let secret = key ? try reader.backupCurrentKey() : nil
            if key && (secret ?? "").isEmpty { throw ServiceBackupIssue.missing }
            value.ai = AI(config: config, endpoint: try config.endpoint().absoluteString, key: secret)
        }
        return try value.checked()
    }

    func checked() throws -> Self {
        guard dav != nil || ai != nil else { throw ServiceBackupIssue.invalid }
        if let d = dav {
            guard d.address.utf8.count <= 2048, let url = URL(string: d.address),
                  url.scheme?.lowercased() == "https", !(url.host ?? "").isEmpty,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  !d.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !d.username.contains(":"), d.username.utf8.count <= 1024,
                  d.username.rangeOfCharacter(from: .controlCharacters) == nil,
                  d.password.map({ (1...8192).contains($0.utf8.count) }) ?? true else { throw ServiceBackupIssue.invalid }
        }
        if let a = ai {
            guard try a.config.validated() == a.config, try a.config.endpoint().absoluteString == a.endpoint,
                  a.key.map({ (1...8192).contains($0.utf8.count) && $0.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil }) ?? true
            else { throw ServiceBackupIssue.invalid }
        }
        return self
    }

    /// 先校验全部字段，再暂存密码。AI 写入失败时回退 WebDAV 密码，不发布半套地址。
    @MainActor
    func apply(_ web: WebDAVSyncStore, _ reader: ReadingAIStore) throws {
        _ = try checked()
        let previous = try dav.flatMap { try web.stageBackupPassword($0) }
        do {
            if let ai {
                var config = ai.config
                if ai.key == nil { config.isEnabled = false }
                try reader.save(config, newKey: ai.key ?? "")
            }
        } catch {
            if dav != nil { try web.undoBackupPassword(previous) }
            throw ServiceBackupIssue.storage
        }
        if let dav { web.commitBackupSettings(dav) }
    }
}

/// 同一目录只维护一份加密文件。读写始终在安全作用域内，旧密文未通过验证时拒绝更新。
enum ServiceBackupFile {
    static let name = "Novelia-Services.nvb"
    static func load(_ bookmark: Data) throws -> Data? {
        try BackupDirectory.access(bookmark) { try read(in: $0) }
    }
    static func read(in folder: URL) throws -> Data? {
        let url = folder.appendingPathComponent(name)
        do {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink == false,
                  let size = info.fileSize, (1...BackupEnvelope.limit).contains(size) else { throw ServiceBackupIssue.changed }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard let file = try handle.read(upToCount: BackupEnvelope.limit + 1), file.count == size else {
                throw ServiceBackupIssue.changed
            }
            return file
        } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    static func save(_ bytes: Data, previous: Data?, in folder: URL) throws {
        guard try read(in: folder) == previous else { throw ServiceBackupIssue.changed }
        let url = folder.appendingPathComponent(name)
        let tmp = folder.appendingPathComponent(UUID().uuidString + ".partial")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try bytes.write(to: tmp, options: .withoutOverwriting)
        guard try Data(contentsOf: tmp) == bytes else { throw ServiceBackupIssue.storage }
        if previous == nil { try FileManager.default.moveItem(at: tmp, to: url) }
        else { _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp) }
        guard try read(in: folder) == bytes else { throw ServiceBackupIssue.storage }
    }
}
