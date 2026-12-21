import Combine
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Root 持有的文库/导入文件 Store，负责 WenkuEPUB 目录、索引、封面和元数据。
/// 远端文库查询由 WenkuStore 负责；保留 LocalWenkuEPUB 记录与文件恢复/同步约定。
@MainActor
final class WenkuLocalLibraryStore: ObservableObject {
    @Published private(set) var books: [LocalWenkuEPUB] = []
    @Published private(set) var activeDownloadKeys: Set<String> = []
    @Published private(set) var downloadProgress: [String: NovelFileTransferProgress] = [:]
    @Published private(set) var downloadErrors: [String: String] = [:]
    @Published private(set) var completedDownloadKeys: Set<String> = []
    private var activeDownloadTasks: [String: Task<Void, Never>] = [:]
    private let fileManager: FileManager
    private let directory: URL
    private let repository: LocalLibraryRepository<LocalWenkuEPUB>
    private var hasLoaded = false
    var isReady: Bool { hasLoaded }
    @Published private(set) var isLoading = true
    @Published private(set) var storageError: String?
    private let fileCopier: LocalLibraryFileCopier
    let downloadQueue: DownloadQueue?
    private var isRefreshingMetadata = false
    private let importGate = SerialAsyncGate()

    init(fileManager: FileManager = .default, directory: URL? = nil,
         indexWriter: LocalLibraryIndexWriter = LocalLibraryIndexWriter(),
         fileCopier: LocalLibraryFileCopier = LocalLibraryFileCopier(),
         downloadQueue: DownloadQueue? = nil) {
        self.fileManager = fileManager
        self.fileCopier = fileCopier
        self.downloadQueue = downloadQueue
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let directory = directory ?? support.appendingPathComponent("WenkuEPUB", isDirectory: true)
        self.directory = directory
        let indexURL = directory.appendingPathComponent("library.json")
        repository = LocalLibraryRepository(url: indexURL, writer: indexWriter) { saved in
            LibraryOrganizer.uniqueRecords(
                saved.filter { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.filename).path) },
                id: { $0.id }, date: { $0.addedAt })
        }
    }

    func loadIfNeeded() async throws {
        guard !hasLoaded else { return }
        do {
            try await repository.load { if books != $0 { books = $0 } }
            storageError = nil
            isLoading = false
            hasLoaded = true
        } catch {
            isLoading = false
            if !(error is CancellationError) { storageError = "书库索引读取失败，原文件已保留。请重试或导出日志排查。" }
            throw error
        }
    }

    @discardableResult
    private func commit<Value>(_ change: (inout [LocalWenkuEPUB]) throws -> Value) async throws -> Value {
        try await loadIfNeeded()
        return try await repository.update(change) { if books != $0 { books = $0 } }
    }

    func fileURL(for book: LocalWenkuEPUB) -> URL {
        directory.appendingPathComponent(book.filename)
    }

    /// 由 Store / 统一下载队列持有文库分卷下载任务，关闭下载面板后不中断，完成后直接登记书库。
    func startDownload(
        key: String,
        filename: String,
        title: String,
        parentWenkuID: String,
        parentWenkuTitle: String,
        volumeID: String,
        recovery: DownloadRequestSnapshot.Volume? = nil,
        fetch: @escaping (URL) async throws -> Void,
        prepareForIntake: @escaping @MainActor (URL) async throws -> URL? = { $0 }
    ) {
        if let queue = downloadQueue {
            _ = queue.enqueue(
                id: "wenku:\(key)",
                kind: .wenkuVolume,
                lane: .file,
                title: title,
                subtitle: parentWenkuTitle.isEmpty ? "文库分卷 EPUB" : parentWenkuTitle,
                request: recovery.map(DownloadRequestSnapshot.volume),
                onQueued: { [weak self] in
                    self?.activeDownloadKeys.insert(key)
                    self?.downloadProgress[key] = .queued
                    self?.downloadErrors[key] = nil
                    self?.completedDownloadKeys.remove(key)
                },
                onCancelWhileQueued: { [weak self] in
                    self?.activeDownloadKeys.remove(key)
                    self?.downloadProgress[key] = nil
                },
                work: { [weak self] report in
                    guard let self else { return }
                    try await self.runVolumeDownload(
                        key: key,
                        filename: filename,
                        title: title,
                        parentWenkuID: parentWenkuID,
                        parentWenkuTitle: parentWenkuTitle,
                        volumeID: volumeID,
                        fetch: fetch,
                        onProgress: { transfer in
                            report(transfer.fraction, transfer.queueDetailLabel)
                        },
                        prepareForIntake: prepareForIntake
                    )
                }
            )
            return
        }
        guard activeDownloadTasks[key] == nil, !activeDownloadKeys.contains(key) else { return }
        activeDownloadKeys.insert(key)
        downloadProgress[key] = .waiting
        downloadErrors[key] = nil
        completedDownloadKeys.remove(key)
        activeDownloadTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer { self.activeDownloadTasks[key] = nil }
            _ = try? await self.runVolumeDownload(
                key: key,
                filename: filename,
                title: title,
                parentWenkuID: parentWenkuID,
                parentWenkuTitle: parentWenkuTitle,
                volumeID: volumeID,
                fetch: fetch,
                onProgress: nil,
                prepareForIntake: prepareForIntake
            )
        }
    }

    private func runVolumeDownload(
        key: String,
        filename: String,
        title: String,
        parentWenkuID: String,
        parentWenkuTitle: String,
        volumeID: String,
        fetch: @escaping (URL) async throws -> Void,
        onProgress: (@MainActor (NovelFileTransferProgress) -> Void)?,
        prepareForIntake: @escaping @MainActor (URL) async throws -> URL?
    ) async throws {
        activeDownloadKeys.insert(key)
        downloadProgress[key] = .waiting
        onProgress?(.waiting)
        defer {
            activeDownloadKeys.remove(key)
            downloadProgress[key] = nil
        }
        do {
            try await loadIfNeeded()
            try Task.checkCancellation()
            let transaction = try intakeTransaction(for: filename)
            defer { transaction.finish() }
            let downloaded = transaction.downloadURL
            try await NovelFileTransferObservation.observe({ value in
                self.downloadProgress[key] = value
                onProgress?(value)
            }) {
                if try self.downloadQueue?.restoreFile(id: "wenku:\(key)", to: downloaded) != true {
                    try await fetch(downloaded)
                }
            }
            downloadProgress[key] = .preparing
            onProgress?(.preparing)
            guard let prepared = try await prepareForIntake(downloaded) else {
                throw CancellationError()
            }
            try Task.checkCancellation()
            let destination = try transaction.install(prepared)
            try await registerDownloadedFile(at: destination, title: title,
                parentWenkuID: parentWenkuID, parentWenkuTitle: parentWenkuTitle, volumeID: volumeID)
            transaction.markCommitted()
            completedDownloadKeys.insert(key)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if !Task.isCancelled {
                downloadErrors[key] = error.localizedDescription
            }
            throw error
        }
    }

    func cancelDownload(key: String) {
        downloadQueue?.cancel(id: "wenku:\(key)")
        activeDownloadTasks[key]?.cancel()
        activeDownloadTasks[key] = nil
    }

    func syncFiles(for book: LocalWenkuEPUB) -> [String: URL] {
        var files = [book.filename: fileURL(for: book)]
        if let coverFilename = book.coverFilename, let coverURL = coverURL(for: book) {
            files[coverFilename] = coverURL
        }
        return files
    }

    func restoreFromSync(_ book: LocalWenkuEPUB, files: [String: URL]) async throws {
        try await loadIfNeeded()
        guard !books.contains(where: { $0.id == book.id }) else { return }
        guard let source = files[book.filename] else { throw CocoaError(.fileReadNoSuchFile) }
        let destination = directory.appendingPathComponent("sync-\(UUID().uuidString).\(book.resolvedFileFormat.fileExtension)")
        var copied: [LibraryFileIdentity] = []
        var restored = book
        // 文件名属于本机，不改变书籍 ID、版本时间及内容身份。
        restored = LocalWenkuEPUB(id: book.id, title: book.title, filename: destination.lastPathComponent,
            addedAt: book.addedAt, lastLocatorJSON: book.lastLocatorJSON, bookDescription: book.bookDescription,
            author: book.author, coverFilename: nil, metadataLoaded: book.metadataLoaded,
            fileFormat: book.fileFormat, sourceWebNovel: book.sourceWebNovel, metadataUpdatedAt: book.metadataUpdatedAt, parentWenkuID: book.parentWenkuID, parentWenkuTitle: book.parentWenkuTitle, volumeID: book.volumeID, wenkuAssociationUpdatedAt: book.wenkuAssociationUpdatedAt)
        do {
            copied.append(try await fileCopier.copy(from: source, to: destination))
            if let name = book.coverFilename, let source = files[name] {
                let cover = directory.appendingPathComponent("cover-\(UUID().uuidString).jpg")
                copied.append(try await fileCopier.copy(from: source, to: cover))
                restored.coverFilename = cover.lastPathComponent
            }
            try await commit { records in
                guard !records.contains(where: { $0.id == book.id }) else { throw CocoaError(.fileWriteFileExists) }
                records.insert(restored, at: 0)
            }
        } catch { await fileCopier.removeOwned(copied); throw error }
    }

    func replaceFromSync(_ book: LocalWenkuEPUB, files: [String: URL]) async throws {
        try await loadIfNeeded()
        guard let old = books.first(where: { $0.id == book.id }), let source = files[book.filename] else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let destination = directory.appendingPathComponent("sync-\(UUID().uuidString).\(book.resolvedFileFormat.fileExtension)")
        var copied: [LibraryFileIdentity] = []
        var replacement = LocalWenkuEPUB(id: book.id, title: book.title, filename: destination.lastPathComponent,
            addedAt: book.addedAt, lastLocatorJSON: book.lastLocatorJSON, bookDescription: book.bookDescription,
            author: book.author, coverFilename: nil, metadataLoaded: book.metadataLoaded,
            fileFormat: book.fileFormat, sourceWebNovel: book.sourceWebNovel, metadataUpdatedAt: book.metadataUpdatedAt, parentWenkuID: book.parentWenkuID, parentWenkuTitle: book.parentWenkuTitle, volumeID: book.volumeID, wenkuAssociationUpdatedAt: book.wenkuAssociationUpdatedAt)
        let obsolete: [LibraryFileIdentity]
        do {
            copied.append(try await fileCopier.copy(from: source, to: destination))
            if let name = book.coverFilename, let source = files[name] {
                let cover = directory.appendingPathComponent("cover-\(UUID().uuidString).jpg")
                copied.append(try await fileCopier.copy(from: source, to: cover))
                replacement.coverFilename = cover.lastPathComponent
            }
            obsolete = try await commit { records in
                guard let index = records.firstIndex(where: { $0.id == book.id }), records[index] == old else {
                    throw CocoaError(.fileWriteUnknown)
                }
                records[index] = replacement
                return LibraryFileIdentity.obsolete(old, in: directory, remaining: records)
            }
        } catch { await fileCopier.removeOwned(copied); throw error }
        await fileCopier.removeOwned(obsolete)
    }

    /// 手工关联只修改索引，不改文件、身份或阅读位置；与书库信息共用修改时间参与同步。
    func updateWenkuAssociation(id: UUID, parentID: String?, parentTitle: String?, volumeID: String?, now: Date = Date()) async throws {
        let parent = Self.cleaned(parentID), volume = Self.cleaned(volumeID)
        guard (parent == nil && volume == nil) || (parent != nil && volume != nil) else {
            throw WenkuLocalLibraryError.invalidAssociation
        }
        try await loadIfNeeded()
        try await commit { records in
            guard let index = records.firstIndex(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
            records[index].parentWenkuID = parent
            records[index].parentWenkuTitle = parent == nil ? nil : (Self.cleaned(parentTitle) ?? parent)
            records[index].volumeID = volume
            records[index].wenkuAssociationUpdatedAt = now
            records[index].metadataUpdatedAt = now
        }
    }

    enum CoverChange {
        case keep, remove
        case replace(UIImage)
    }

    /// 修改书库显示的书名、作者、简介与封面。只改索引记录与封面文件，不改书籍文件，
    /// 内容哈希不变，阅读进度、书签与统计不受影响；修改时间随书籍同步给其他设备。
    func updateMetadata(id: UUID, title: String, author: String?, description: String?,
                        cover: CoverChange, now: Date = Date()) async throws {
        try await loadIfNeeded()
        guard let old = books.first(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        var book = old
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty { book.title = String(cleanTitle.prefix(200)) }
        book.author = Self.cleaned(author)
        book.bookDescription = Self.cleaned(description)
        book.metadataLoaded = true
        book.metadataUpdatedAt = now
        var newCover: String?
        do {
            switch cover {
            case .keep: break
            case .remove: book.coverFilename = nil
            case .replace(let image):
                newCover = try await saveCoverInBackground(image, id: UUID())
                book.coverFilename = newCover
            }
            try await commit { records in
                guard let index = records.firstIndex(where: { $0.id == id }), records[index] == old else {
                    throw CocoaError(.fileWriteUnknown)
                }
                records[index] = book
            }
        } catch {
            await fileCopier.remove(newCover.map { [directory.appendingPathComponent($0)] } ?? [])
            throw error
        }
        if book.coverFilename != old.coverFilename { await fileCopier.remove([coverFileURL(for: old)].compactMap { $0 }) }
    }

    /// 网络等待期间可能已有本机编辑或文件版本替换，应用前重新比较版本与修改时间。
    /// 复制封面期间再次编辑／删除时仍拒绝旧快照提交，由调用方重试合并。
    func applySyncedMetadata(_ remote: LocalWenkuEPUB, cover: URL?) async throws {
        try await loadIfNeeded()
        guard let old = books.first(where: { $0.id == remote.id }),
              old.addedAt == remote.addedAt,
              (remote.metadataUpdatedAt ?? .distantPast) > (old.metadataUpdatedAt ?? .distantPast) else { return }
        var book = old
        book.title = remote.title
        book.author = remote.author
        book.bookDescription = remote.bookDescription
        book.metadataLoaded = true
        book.metadataUpdatedAt = remote.metadataUpdatedAt
        // 旧客户端缺少关联字段时，普通信息编辑不能被解释为解除关联。
        let explicitAssociation = remote.wenkuAssociationUpdatedAt.map { $0 > (old.wenkuAssociationUpdatedAt ?? .distantPast) } ?? false
        let legacyKnownAssociation = remote.wenkuAssociationUpdatedAt == nil && old.wenkuAssociationUpdatedAt == nil && remote.parentWenkuID != nil
        if explicitAssociation || legacyKnownAssociation {
            book.parentWenkuID = remote.parentWenkuID
            book.parentWenkuTitle = remote.parentWenkuTitle
            book.volumeID = remote.volumeID
            book.wenkuAssociationUpdatedAt = remote.wenkuAssociationUpdatedAt
        }
        var copied: [LibraryFileIdentity] = []
        do {
            if remote.coverFilename == nil { book.coverFilename = nil }
            else if let cover {
                let target = directory.appendingPathComponent("cover-\(UUID().uuidString).jpg")
                copied.append(try await fileCopier.copy(from: cover, to: target))
                book.coverFilename = target.lastPathComponent
            }
            try await commit { records in
                guard let index = records.firstIndex(where: { $0.id == remote.id }), records[index] == old else {
                    throw CocoaError(.fileWriteUnknown)
                }
                records[index] = book
            }
        } catch { await fileCopier.removeOwned(copied); throw error }
        if book.coverFilename != old.coverFilename { await fileCopier.remove([coverFileURL(for: old)].compactMap { $0 }) }
    }

    private static func cleaned(_ text: String?) -> String? {
        let value = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : String(value.prefix(4000))
    }

    func coverURL(for book: LocalWenkuEPUB) -> URL? {
        guard let url = coverFileURL(for: book) else { return nil }
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    /// 供列表行使用的低成本 URL；加载器在主线程之外检查文件是否存在并解码图片。
    func coverFileURL(for book: LocalWenkuEPUB) -> URL? {
        book.coverFilename.map { directory.appendingPathComponent($0) }
    }

    func intakeTransaction(for filename: String) throws -> LibraryFileTransaction {
        try LibraryFileTransaction(directory: directory, filename: Self.safeFilename(filename), fileManager: fileManager)
    }

    /// 工具箱输出仍需保留供分享。只复制到独占目录，待复制完成后再选书库文件名。
    func importCopy(from source: URL, filename: String, title: String) async throws {
        let transaction = try intakeTransaction(for: filename)
        defer { transaction.finish() }
        try await fileCopier.copy(from: source, to: transaction.downloadURL)
        let destination = try transaction.install(transaction.downloadURL)
        try await registerDownloadedFile(at: destination, title: title, source: .import)
        transaction.markCommitted()
    }

    /// 内容相同的本地书籍，通过 SHA-256 比较（按文件缓存哈希）。
    /// 大小不同的文件内容必然不同，先比较大小，只为大小相同的书计算哈希，避免大书库每次导入都读全部文件。
    private func existingBook(withContentHash hash: String, format: WebNovelFileFormat, size: Int?) async -> LocalWenkuEPUB? {
        for book in books where book.resolvedFileFormat == format {
            let url = directory.appendingPathComponent(book.filename)
            if let size, let existingSize = Self.fileSize(url), existingSize != size { continue }
            guard fileManager.fileExists(atPath: url.path),
                  let existing = try? await TXTBookCache.shared.contentHash(of: url) else { continue }
            if existing == hash { return book }
        }
        return nil
    }

    // 文件由调用方的入库事务持有，登记失败时仅清理本方法生成的封面。
    func registerDownloadedFile(at fileURL: URL, title: String, source: TXTLoadSource = .download,
                                trace: String = DiagnosticContext.newTraceID(), parentWenkuID: String? = nil,
                                parentWenkuTitle: String? = nil, volumeID: String? = nil) async throws {
        try await loadIfNeeded()
        guard fileURL.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else {
            throw WenkuLocalLibraryError.invalidEPUB
        }
        let format: WebNovelFileFormat
        switch fileURL.pathExtension.lowercased() {
        case "epub": format = .epub
        case "txt": format = .txt
        default:
            throw WenkuLocalLibraryError.unsupportedFile
        }

        if format == .txt {
            // 此处只解码一次；缓存的文本使首次打开只需解析。
            let newHash: String
            do {
                newHash = try await TXTBookCache.shared.validateDecodable(at: fileURL, source: source, trace: trace)
            } catch {
                throw WenkuLocalLibraryError.invalidTXT
            }
            if let existing = await existingBook(withContentHash: newHash, format: .txt, size: Self.fileSize(fileURL)) {
                throw LocalLibraryDuplicateError(existingTitle: existing.title, contentHash: newHash)
            }
            let book = LocalWenkuEPUB(
                id: UUID(), title: title, filename: fileURL.lastPathComponent,
                addedAt: Date(), metadataLoaded: true, fileFormat: .txt, parentWenkuID: parentWenkuID, parentWenkuTitle: parentWenkuTitle, volumeID: volumeID
            )
            try await insertImported(book, hash: newHash)
            return
        }

        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            throw WenkuLocalLibraryError.invalidEPUB
        }
        let signature = try? handle.read(upToCount: 2)
        try? handle.close()
        guard signature == Data([0x50, 0x4b]) else {
            throw WenkuLocalLibraryError.invalidEPUB
        }

        let newHash = try await TXTBookCache.shared.contentHash(of: fileURL)
        let metadata = await Self.metadata(for: fileURL)
        // 在元数据读取后检查，覆盖同一本 EPUB 被重复导入或下载的情况。
        if let existing = await existingBook(withContentHash: newHash, format: .epub, size: Self.fileSize(fileURL)) {
            throw LocalLibraryDuplicateError(existingTitle: existing.title, contentHash: newHash)
        }
        let id = UUID()
        let coverFilename = try? await saveCoverInBackground(metadata.cover, id: id)
        let book = LocalWenkuEPUB(
            id: id,
            title: metadata.title ?? title,
            filename: fileURL.lastPathComponent,
            addedAt: Date(),
            bookDescription: metadata.description,
            author: metadata.author,
            coverFilename: coverFilename,
            metadataLoaded: true,
            fileFormat: .epub, parentWenkuID: parentWenkuID, parentWenkuTitle: parentWenkuTitle, volumeID: volumeID
        )
        do { try await insertImported(book, hash: newHash) }
        catch {
            await fileCopier.remove(coverFilename.map { [directory.appendingPathComponent($0)] } ?? [])
            throw error
        }
    }

    /// 重复内容检查与提交共用串行入口；检查读取的始终是前一笔成功提交的书库。
    private func insertImported(_ book: LocalWenkuEPUB, hash: String) async throws {
        try await importGate.run {
            if let existing = await existingBook(withContentHash: hash, format: book.resolvedFileFormat,
                                                  size: Self.fileSize(fileURL(for: book))) {
                throw LocalLibraryDuplicateError(existingTitle: existing.title, contentHash: hash)
            }
            try await commit { $0.insert(book, at: 0) }
        }
    }

    func importForMove(from source: URL, sourceBook: DownloadedWebNovel) async throws -> LocalWenkuEPUB {
        try await loadIfNeeded()
        let format: WebNovelFileFormat = source.pathExtension.lowercased() == "txt" ? .txt : .epub
        let destination = directory.appendingPathComponent("move-\(UUID().uuidString).\(format.fileExtension)")
        var copied: [LibraryFileIdentity] = []
        do {
            copied.append(try await fileCopier.copy(from: source, to: destination))
            let metadata = format == .epub ? await Self.metadata(for: destination) : (title: nil, description: nil, author: nil, cover: nil)
            let id = UUID()
            let coverFilename = try await saveCoverInBackground(metadata.cover, id: id)
            if let coverFilename { copied.append(try LibraryFileIdentity(at: directory.appendingPathComponent(coverFilename))) }
            let book = LocalWenkuEPUB(id: id, title: metadata.title ?? sourceBook.novel.title,
                filename: destination.lastPathComponent, addedAt: sourceBook.downloadedAt,
                bookDescription: metadata.description, author: metadata.author ?? sourceBook.novel.author,
                coverFilename: coverFilename, metadataLoaded: true, fileFormat: format, sourceWebNovel: sourceBook)
            try await commit { $0.insert(book, at: 0) }
            return book
        } catch { await fileCopier.removeOwned(copied); throw error }
    }

    func removeForMove(_ book: LocalWenkuEPUB) async throws {
        try await remove(book, forMove: true)
    }

    func remove(_ book: LocalWenkuEPUB) async throws {
        try await remove(book, forMove: false)
    }

    // 移动必须匹配完整快照。普通删除允许元数据变化，但不能删掉同 ID 的新版本。
    private func remove(_ book: LocalWenkuEPUB, forMove: Bool) async throws {
        let obsolete = try await commit { records -> [LibraryFileIdentity] in
            guard let current = records.first(where: { $0.id == book.id }) else {
                if forMove { throw CocoaError(.fileWriteUnknown) }
                return []
            }
            guard current.filename == book.filename && current.addedAt == book.addedAt,
                  !forMove || current == book else { throw CocoaError(.fileWriteUnknown) }
            records.removeAll { $0.id == book.id }
            return LibraryFileIdentity.obsolete(current, in: directory, remaining: records)
        }
        await fileCopier.removeOwned(obsolete)
    }

    func refreshMissingMetadata() async {
        guard !isRefreshingMetadata else { return }
        isRefreshingMetadata = true
        defer { isRefreshingMetadata = false }
        do {
            try await loadIfNeeded()
            storageError = nil
            let pending = books.filter { $0.metadataLoaded != true }
            let originals = Dictionary(uniqueKeysWithValues: pending.map { ($0.id, $0) })
            guard !pending.isEmpty else { return }
            var patches: [LocalWenkuEPUB] = []
            var newCovers: [URL] = []
            do {
                for old in pending {
                    try Task.checkCancellation()
                    let metadata = await Self.metadata(for: fileURL(for: old))
                    let cover = try await saveCoverInBackground(metadata.cover, id: UUID())
                    if let cover { newCovers.append(directory.appendingPathComponent(cover)) }
                    var book = old
                    if let title = metadata.title { book.title = title }
                    book.bookDescription = metadata.description
                    book.author = metadata.author
                    book.coverFilename = cover
                    book.metadataLoaded = true
                    patches.append(book)
                }
                try await commit { records in
                    for book in patches {
                        guard let index = records.firstIndex(where: { $0.id == book.id }), records[index] == originals[book.id] else { continue }
                        records[index] = book
                    }
                }
                let used = Set(books.compactMap(\.coverFilename))
                await fileCopier.remove(newCovers.filter { !used.contains($0.lastPathComponent) })
            } catch { await fileCopier.remove(newCovers); throw error }
        } catch {
            if !(error is CancellationError) { storageError = "书籍信息保存失败，请重试。" }
        }
    }

    private func saveCoverInBackground(_ image: UIImage?, id: UUID) async throws -> String? {
        guard let image else { return nil }
        let filename = "cover-\(id.uuidString).jpg"
        let url = directory.appendingPathComponent(filename)
        return try await Task.detached(priority: .utility) {
            guard let data = image.jpegData(compressionQuality: 0.82) else { return nil }
            try data.write(to: url, options: .atomic)
            return filename
        }.value
    }

    nonisolated private static func metadata(for url: URL) async -> (title: String?, description: String?, author: String?, cover: UIImage?) {
        guard let metadata = await EPUBContainer.metadata(
            fileURL: url, coverMaxSize: CGSize(width: 240, height: 320)
        ) else { return (nil, nil, nil, nil) }
        let title = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = metadata.description?
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let author = metadata.authors.joined(separator: ", ")
        return (title?.isEmpty == false ? title : nil, description?.isEmpty == false ? description : nil, author.isEmpty ? nil : author, metadata.cover)
    }

    nonisolated private static func fileSize(_ url: URL) -> Int? {
        try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
    }

    private static func safeFilename(_ filename: String, format: WebNovelFileFormat? = nil) -> String {
        let resolvedFormat = format ?? (URL(fileURLWithPath: filename).pathExtension.lowercased() == "txt" ? .txt : .epub)
        let base = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ."))
        let cleaned = String(base.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(cleaned.isEmpty ? "wenku" : cleaned).\(resolvedFormat.fileExtension)"
    }
}

/// 导入的 TXT 与书库中已有书籍内容相同，因此移除新副本。
struct LocalLibraryDuplicateError: LocalizedError {
    let existingTitle: String
    let contentHash: String

    var errorDescription: String? {
        "书库中已存在相同内容的《\(existingTitle)》，未重复导入。"
    }
}

private enum WenkuLocalLibraryError: LocalizedError {
    case invalidAssociation
    case invalidEPUB
    case invalidTXT
    case unsupportedFile

    var errorDescription: String? {
        switch self {
        case .invalidAssociation: "请同时选择文库作品和分卷。"
        case .invalidEPUB: "该文件不是有效的 EPUB 压缩包。"
        case .invalidTXT: "TXT 文件为空或编码无法识别，暂时无法导入。"
        case .unsupportedFile: "目前只支持导入 .epub 或 .txt 文件。"
        }
    }
}

