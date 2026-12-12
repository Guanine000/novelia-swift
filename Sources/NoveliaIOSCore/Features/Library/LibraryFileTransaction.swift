// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// 一次下载或更新持有一个事务。调用方在 defer 中 finish，索引提交成功后立即 markCommitted。
/// 仅管理暂存目录和新文件，原版本的移除时机由持有书库索引的 Store 决定。
@MainActor
final class LibraryFileTransaction {
    let downloadURL: URL
    private let directory: URL
    private let fileManager: FileManager
    private var staging: FileHandle?
    private var installed: (url: URL, handle: FileHandle)?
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
            staging = try Self.pin(folder)
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }
    }

    /// 主执行器上连续选名、移动和登记。修复副本也沿用原下载名。
    func install(_ prepared: URL) throws -> URL {
        guard let staging, !committed, installed == nil,
              Self.matches(staging, at: prepared.deletingLastPathComponent()) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try Task.checkCancellation()
        let handle = try Self.pin(prepared)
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
        installed = (candidate, handle)
        return candidate
    }

    func markCommitted() {
        precondition(installed != nil)
        committed = true
        installed = nil
    }

    func finish() {
        guard let staging else { return }
        if let installed, Self.matches(installed.handle, at: installed.url) {
            try? fileManager.removeItem(at: installed.url)
        }
        installed = nil
        let folder = downloadURL.deletingLastPathComponent()
        if Self.matches(staging, at: folder) { try? fileManager.removeItem(at: folder) }
        self.staging = nil
    }

    // 索引写入会让出执行器，届时同一路径可能已有新主人。持有描述符可防止旧 inode 被重用。
    // App 暂存目录与书库位于同一卷，移动保留文件身份。无法确认身份时禁止按路径删除。
    private static func pin(_ url: URL) throws -> FileHandle {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func matches(_ handle: FileHandle, at url: URL) -> Bool {
        var original = stat(), current = stat()
        return fstat(handle.fileDescriptor, &original) == 0 && lstat(url.path, &current) == 0
            && original.st_dev == current.st_dev && original.st_ino == current.st_ino
    }
}
