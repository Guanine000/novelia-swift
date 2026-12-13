// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// 一次下载、导入或更新持有一个事务。调用方在 defer 中 finish，索引提交成功后立即 markCommitted。
/// 仅管理暂存目录和新文件，调用方在索引提交成功后负责移除原版本。
@MainActor
final class LibraryFileTransaction {
    let downloadURL: URL
    private let directory: URL
    private let fileManager: FileManager
    private var staging: FileHandle?
    private var installed: LibraryFileIdentity?
    private var committed = false

    init(directory: URL, filename: String, fileManager: FileManager = .default) throws {
        guard !filename.isEmpty, filename != ".", filename != "..", !filename.contains("/") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        self.directory = directory
        self.fileManager = fileManager
        let folder = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        downloadURL = folder.appendingPathComponent(filename)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            staging = try LibraryFileIdentity.pin(folder)
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }
    }

    /// 主执行器上连续选名、移动和登记。修复副本也沿用原下载名。
    func install(_ prepared: URL) throws -> URL {
        guard let staging, !committed, installed == nil,
              LibraryFileIdentity.matches(staging, at: prepared.deletingLastPathComponent()) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try Task.checkCancellation()
        let handle = try LibraryFileIdentity.pin(prepared)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let base = downloadURL.deletingPathExtension().lastPathComponent
        let ext = downloadURL.pathExtension
        var candidate = directory.appendingPathComponent(downloadURL.lastPathComponent)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base)-\(suffix).\(ext)")
            suffix += 1
        }
        try fileManager.moveItem(at: prepared, to: candidate)
        installed = LibraryFileIdentity(url: candidate, handle: handle)
        return candidate
    }

    func markCommitted() {
        precondition(installed != nil)
        committed = true
        installed = nil
    }

    func finish() {
        guard let staging else { return }
        installed?.removeIfUnchanged(using: fileManager)
        installed = nil
        let folder = downloadURL.deletingLastPathComponent()
        if LibraryFileIdentity.matches(staging, at: folder) { try? fileManager.removeItem(at: folder) }
        self.staging = nil
    }
}

/// 跨异步边界保留文件身份，供下载、跨库复制和同步回滚共用。
struct LibraryFileIdentity: Sendable {
    let url: URL
    fileprivate let handle: FileHandle

    fileprivate init(url: URL, handle: FileHandle) {
        self.url = url
        self.handle = handle
    }

    init(at url: URL) throws {
        self.init(url: url, handle: try Self.pin(url))
    }

    func moved(to destination: URL) -> Self {
        Self(url: destination, handle: handle)
    }

    func removeIfUnchanged(using manager: FileManager = .default) {
        guard Self.matches(handle, at: url) else { return }
        try? manager.removeItem(at: url)
    }

    // 索引写入会让出执行器，届时同一路径可能已有新主人。持有描述符可防止旧 inode 被重用。
    // App 暂存目录与书库位于同一卷，移动保留文件身份。无法确认身份时禁止按路径删除。
    fileprivate static func pin(_ url: URL) throws -> FileHandle {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    fileprivate static func matches(_ handle: FileHandle, at url: URL) -> Bool {
        var original = stat(), current = stat()
        return fstat(handle.fileDescriptor, &original) == 0 && lstat(url.path, &current) == 0
            && original.st_dev == current.st_dev && original.st_ino == current.st_ino
    }
}

extension LibraryFileIdentity {
    // 在串行修改索引时用候选快照核对共享路径。无法固定身份时保留文件，避免误删。
    static func obsolete(_ book: DownloadedWebNovel, in directory: URL, remaining: [DownloadedWebNovel]) -> [Self] {
        guard !remaining.contains(where: { $0.fileFilename == book.fileFilename }),
              let file = try? Self(at: directory.appendingPathComponent(book.fileFilename)) else { return [] }
        return [file]
    }

    static func obsolete(_ book: LocalWenkuEPUB, in directory: URL, remaining: [LocalWenkuEPUB]) -> [Self] {
        [book.filename, book.coverFilename].compactMap { $0 }.compactMap { name in
            guard !remaining.contains(where: { $0.filename == name || $0.coverFilename == name }) else { return nil }
            return try? Self(at: directory.appendingPathComponent(name))
        }
    }
}
