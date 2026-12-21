import Combine
import Foundation

/// Root 持有的网络小说下载与本地记录 Store，通过 NovelDownloadService 获取 EPUB。
/// 管理 WebNovelDownloads 文件、library.json 和进度/错误；保留记录身份及同步兼容。
@MainActor
final class WebNovelDownloadStore: ObservableObject {
    @Published private(set) var books: [DownloadedWebNovel] = []
    @Published private(set) var progress: [String: NovelFileTransferProgress] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var completedNovelIDs: Set<String> = []
    private var activeDownloadTasks: [String: Task<Void, Never>] = [:]

    private let fileManager: FileManager
    private let directory: URL
    private let syncFileCopier: LocalLibraryFileCopier
    private let api: any NovelDownloadService
    private let repository: LocalLibraryRepository<DownloadedWebNovel>
    /// App 集成层校验新 EPUB 并尝试承接阅读状态；默认无操作，供独立存储验证使用。
    private let prepareEPUBUpdate: (DownloadedWebNovel, URL, URL) async throws -> Void
    private let prepareTXTUpdate: (URL, URL) async throws -> Void
    private let downloadQueue: DownloadQueue?
    private var hasLoaded = false
    var isReady: Bool { hasLoaded }
    @Published private(set) var isLoading = true
    @Published private(set) var storageError: String?

    init(api: any NovelDownloadService, fileManager: FileManager = .default, directory: URL? = nil,
         indexWriter: LocalLibraryIndexWriter = LocalLibraryIndexWriter(),
         fileCopier: LocalLibraryFileCopier = LocalLibraryFileCopier(),
         downloadQueue: DownloadQueue? = nil,
         prepareTXTUpdate: @escaping (URL, URL) async throws -> Void = { _, _ in },
         prepareEPUBUpdate: @escaping (DownloadedWebNovel, URL, URL) async throws -> Void = { _, _, _ in }) {
        self.api = api
        self.fileManager = fileManager
        self.syncFileCopier = fileCopier
        self.downloadQueue = downloadQueue
        self.prepareTXTUpdate = prepareTXTUpdate
        self.prepareEPUBUpdate = prepareEPUBUpdate
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let directory = directory ?? support.appendingPathComponent("WebNovelDownloads", isDirectory: true)
        self.directory = directory
        let indexURL = directory.appendingPathComponent("library.json")
        repository = LocalLibraryRepository(url: indexURL, writer: indexWriter) { saved in
            LibraryOrganizer.uniqueRecords(
                saved.filter { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.fileFilename).path) },
                id: { $0.id }, date: { $0.downloadedAt })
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
            if !(error is CancellationError) { storageError = "网络小说书库索引读取失败，原文件已保留。请重试或导出日志排查。" }
            throw error
        }
    }

    @discardableResult
    private func commit<Value>(_ change: (inout [DownloadedWebNovel]) throws -> Value) async throws -> Value {
        try await loadIfNeeded()
        return try await repository.update(change) { if books != $0 { books = $0 } }
    }

    func isDownloaded(_ novelID: String) -> Bool {
        books.contains { $0.id == novelID }
    }

    /// 由 Store / 统一下载队列持有下载任务，关闭下载面板后不中断；同本小说在途或排队时忽略重复启动。
    func startDownload(_ novel: Novel, mode: WebNovelDownloadMode, translationSource: NovelTranslationSource?,
                       file: WebNovelFileDownload? = nil,
                       prepareForIntake: @escaping @MainActor (URL) async throws -> URL? = { $0 }) {
        if let queue = downloadQueue {
            let formatText = file?.fileType == .txt ? "网络 TXT" : "\(mode.title) EPUB"
            _ = queue.enqueue(
                id: "web:\(novel.id)",
                kind: .webNovel,
                lane: .file,
                title: novel.title,
                subtitle: formatText,
                request: .web(novel.catalogOnly, mode, translationSource, file),
                onQueued: { [weak self] in
                    self?.completedNovelIDs.remove(novel.id)
                    self?.errors[novel.id] = nil
                    self?.progress[novel.id] = .queued
                },
                onCancelWhileQueued: { [weak self] in
                    if self?.progress[novel.id] == .queued {
                        self?.progress[novel.id] = nil
                    }
                },
                work: { [weak self] report in
                    guard let self else { return }
                    let ok = await self.download(
                        novel,
                        mode: mode,
                        translationSource: translationSource,
                        file: file,
                        onProgress: { transfer in
                            report(transfer.fraction, transfer.queueDetailLabel)
                        },
                        prepareForIntake: prepareForIntake
                    )
                    if Task.isCancelled { throw CancellationError() }
                    if ok {
                        self.completedNovelIDs.insert(novel.id)
                    } else if let message = self.errors[novel.id] {
                        throw NSError(domain: "WebNovelDownloadStore", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
                    } else {
                        throw CancellationError()
                    }
                }
            )
            return
        }
        guard activeDownloadTasks[novel.id] == nil, progress[novel.id] == nil else { return }
        completedNovelIDs.remove(novel.id)
        errors[novel.id] = nil
        activeDownloadTasks[novel.id] = Task { [weak self] in
            guard let self else { return }
            let ok = await self.download(novel, mode: mode, translationSource: translationSource,
                                         file: file, prepareForIntake: prepareForIntake)
            self.activeDownloadTasks[novel.id] = nil
            if ok { self.completedNovelIDs.insert(novel.id) }
        }
    }

    func cancelDownload(novelID: String) {
        downloadQueue?.cancel(id: "web:\(novelID)")
        activeDownloadTasks[novelID]?.cancel()
        activeDownloadTasks[novelID] = nil
    }

    func download(_ novel: Novel, mode: WebNovelDownloadMode, translationSource: NovelTranslationSource?,
                  file: WebNovelFileDownload? = nil,
                  onProgress: (@MainActor (NovelFileTransferProgress) -> Void)? = nil,
                  prepareForIntake: @MainActor (URL) async throws -> URL?) async -> Bool {
        guard novel.isRemote,
              let providerId = novel.providerId,
              let novelId = novel.novelId,
              progress[novel.id] == nil || progress[novel.id] == .queued else { return false }

        errors[novel.id] = nil
        progress[novel.id] = .waiting
        onProgress?(.waiting)
        defer { progress[novel.id] = nil }

        do {
            try await loadIfNeeded()
            try Task.checkCancellation()
            let original = books.first { $0.id == novel.id }
            let request = file ?? WebNovelFileDownload.legacy(mode: mode, translationSource: translationSource)
            let effectiveSource = request.effectiveTranslations.first
            let filename = file == nil
                ? mode.legacyEPUBFilename(title: novel.title, translationSource: effectiveSource)
                : request.filename(chineseTitle: novel.title, japaneseTitle: novel.originalTitle)
            let transaction = try LibraryFileTransaction(directory: directory, filename: filename, fileManager: fileManager)
            defer { transaction.finish() }
            let downloaded = transaction.downloadURL
            try await NovelFileTransferObservation.observe({ value in
                self.progress[novel.id] = value
                onProgress?(value)
            }) {
                if file == nil {
                    try await api.downloadWebNovelEPUB(
                        to: downloaded,
                        providerId: providerId,
                        novelId: novelId,
                        title: novel.title,
                        translationSource: effectiveSource,
                        mode: mode
                    )
                } else {
                    try await api.downloadWebNovelFile(
                        to: downloaded,
                        providerId: providerId,
                        novelId: novelId,
                        title: novel.title,
                        japaneseTitle: novel.originalTitle,
                        request: request
                    )
                }
            }
            progress[novel.id] = .preparing
            onProgress?(.preparing)

            guard let prepared = try await prepareForIntake(downloaded) else { return false }
            // 作品页重新下载同一本 TXT 也会替换旧文件。首次下载或切换格式不承接。
            if request.fileType == .txt, let original, original.resolvedFileFormat == .txt,
               fileManager.fileExists(atPath: fileURL(for: original).path) {
                try await prepareTXTUpdate(fileURL(for: original), prepared)
                try Task.checkCancellation()
            }
            let dataURL = try transaction.install(prepared)

            let record = DownloadedWebNovel(
                novel: novel,
                fileFilename: dataURL.lastPathComponent,
                downloadedAt: Date(),
                translationSource: effectiveSource,
                downloadMode: request.mode,
                fileFormat: request.fileType == .txt ? .txt : .epub,
                downloadTranslations: file == nil ? nil : request.effectiveTranslations,
                downloadTranslationsMode: file == nil ? nil : request.translationsMode,
                downloadBilingualOrder: file == nil ? nil : request.bilingualOrder,
                downloadFilenameLanguage: file == nil ? nil : request.filenameLanguage
            )
            let obsolete: [LibraryFileIdentity] = try await commit { records in
                let previous = records.first { $0.id == novel.id }
                // 下载和入库确认期间可能已经删除、移走或同步替换了这本书。
                guard previous == original else { throw WebNovelEPUBUpdateError.changed }
                records.removeAll { $0.id == novel.id }
                records.insert(record, at: 0)
                return previous.map { LibraryFileIdentity.obsolete($0, in: directory, remaining: records) } ?? []
            }
            transaction.markCommitted()
            await syncFileCopier.removeOwned(obsolete)
            return true
        } catch is CancellationError {
            return false
        } catch {
            if !Task.isCancelled { errors[novel.id] = error.localizedDescription }
            return false
        }
    }

    /// 手动更新同一下载记录：完整重新生成，沿用语言/译源；内容相同不改变文件或同步时间。
    /// 提交时复核旧记录，防止网络等待期间的删除或移动被重新添加；失败仅清理新临时文件。
    @discardableResult
    func updateEPUB(_ book: DownloadedWebNovel, configuration: WebNovelEPUBUpdateConfiguration? = nil) async throws -> Bool {
        let request = try UpdateWebNovel.Request(book, configuration: configuration)
        guard progress[book.id] == nil else { throw WebNovelEPUBUpdateError.busy }
        guard let queue = downloadQueue else { return try await performUpdate(book, request: request) }
        try Task.checkCancellation()
        let id = "web:\(book.id)"
        let result = UpdateResult()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                result.pending = continuation
                let accepted = enqueueUpdate(book, configuration: configuration, request: request, queue: queue, result: result)
                if !accepted { result.finish(.failure(WebNovelEPUBUpdateError.busy)) }
            }
        } onCancel: {
            Task { @MainActor in
                if result.pending != nil { queue.cancel(id: id) }
            }
        }
    }

    // 重启后不再持有原页面的等待者。执行时仍由 performUpdate 复核书库记录。
    func restoreUpdate(_ book: DownloadedWebNovel, configuration: WebNovelEPUBUpdateConfiguration?) {
        guard let queue = downloadQueue, let request = try? UpdateWebNovel.Request(book, configuration: configuration) else { return }
        _ = enqueueUpdate(book, configuration: configuration, request: request, queue: queue, result: UpdateResult())
    }

    private func enqueueUpdate(_ book: DownloadedWebNovel, configuration: WebNovelEPUBUpdateConfiguration?,
                               request: UpdateWebNovel.Request, queue: DownloadQueue, result: UpdateResult) -> Bool {
        let format = book.resolvedFileFormat == .txt ? "TXT" : "EPUB"
        return queue.enqueue(
            id: "web:\(book.id)", kind: .webNovel, lane: .file, title: book.novel.title, subtitle: "更新 " + format,
            request: .update(book, configuration?.mode, configuration?.translationSource),
            onQueued: { [weak self] in
                self?.progress[book.id] = .queued
                self?.errors[book.id] = nil
            },
            onCancelWhileQueued: { [weak self] in
                self?.progress[book.id] = nil
                result.finish(.failure(CancellationError()))
            }
        ) { [weak self] report in
            do {
                guard let self else { throw CancellationError() }
                let changed = try await self.performUpdate(book, request: request, report: report)
                result.finish(.success(changed))
            } catch {
                result.finish(.failure(error))
                throw error
            }
        }
    }

    // 原调用者只等第一次结果。用户从队列重试时，不能重复恢复旧页面的 continuation。
    @MainActor private final class UpdateResult {
        var pending: CheckedContinuation<Bool, Error>?
        func finish(_ value: Result<Bool, Error>) {
            let current = pending
            pending = nil
            current?.resume(with: value)
        }
    }

    private func performUpdate(_ book: DownloadedWebNovel, request: UpdateWebNovel.Request,
                               report: DownloadQueue.ProgressReporter? = nil) async throws -> Bool {
        if report == nil {
            try await loadIfNeeded()
            guard progress[book.id] == nil else { throw WebNovelEPUBUpdateError.busy }
        }
        progress[book.id] = .waiting
        errors[book.id] = nil
        defer { progress[book.id] = nil }
        let update = UpdateWebNovel(api: api, directory: directory, fileManager: fileManager,
                                    fileCopier: syncFileCopier, repository: repository, prepareEPUBUpdate: prepareEPUBUpdate,
                                    prepareTXTUpdate: prepareTXTUpdate)
        do {
            if report != nil { try await loadIfNeeded() }
            try Task.checkCancellation()
            guard books.first(where: { $0.id == book.id }) == book else { throw WebNovelEPUBUpdateError.changed }
            return try await update.run(request, current: { books.first { $0.id == book.id } },
                                        progress: {
                                            self.progress[book.id] = $0
                                            report?($0.fraction, $0.queueDetailLabel)
                                        },
                                        publish: { if books != $0 { books = $0 } })
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if !(error is CancellationError) { errors[book.id] = error.localizedDescription }
            throw error
        }
    }

    func importForMove(from source: URL, book: LocalWenkuEPUB) async throws -> DownloadedWebNovel {
        try await loadIfNeeded()
        let format = book.resolvedFileFormat
        let novel = book.sourceWebNovel?.novel ?? Novel(id: "local-\(book.id.uuidString)", title: book.title,
            author: book.author ?? "", summary: book.bookDescription ?? "", genres: [], chapters: [], accent: .plum)
        let destination = directory.appendingPathComponent("move-\(UUID().uuidString).\(format.fileExtension)")
        let copied = try await syncFileCopier.copy(from: source, to: destination)
        let record = DownloadedWebNovel(novel: novel, fileFilename: destination.lastPathComponent,
            downloadedAt: book.sourceWebNovel?.downloadedAt ?? book.addedAt,
            translationSource: book.sourceWebNovel?.translationSource,
            downloadMode: book.sourceWebNovel?.downloadMode, fileFormat: format,
            downloadTranslations: book.sourceWebNovel?.downloadTranslations,
            downloadTranslationsMode: book.sourceWebNovel?.downloadTranslationsMode,
            downloadBilingualOrder: book.sourceWebNovel?.downloadBilingualOrder,
            downloadFilenameLanguage: book.sourceWebNovel?.downloadFilenameLanguage)
        do {
            try await commit { records in
                guard !records.contains(where: { $0.id == novel.id }) else { throw WebNovelMoveError.alreadyExists }
                records.insert(record, at: 0)
            }
        } catch { await syncFileCopier.removeOwned([copied]); throw error }
        return record
    }

    func removeForMove(_ book: DownloadedWebNovel) async throws {
        try await remove(book, forMove: true)
    }

    func remove(_ book: DownloadedWebNovel) async throws {
        try await remove(book, forMove: false)
    }

    // 移动必须匹配完整快照。普通删除允许元数据变化，但不能删掉同 ID 的新版本。
    private func remove(_ book: DownloadedWebNovel, forMove: Bool) async throws {
        let obsolete = try await commit { records -> [LibraryFileIdentity] in
            guard let current = records.first(where: { $0.id == book.id }) else {
                if forMove { throw CocoaError(.fileWriteUnknown) }
                return []
            }
            guard current.fileFilename == book.fileFilename && current.downloadedAt == book.downloadedAt,
                  !forMove || current == book else { throw CocoaError(.fileWriteUnknown) }
            records.removeAll { $0.id == book.id }
            return LibraryFileIdentity.obsolete(current, in: directory, remaining: records)
        }
        await syncFileCopier.removeOwned(obsolete)
    }

    func fileURL(for book: DownloadedWebNovel) -> URL {
        directory.appendingPathComponent(book.fileFilename)
    }

    func syncFiles(for book: DownloadedWebNovel) -> [String: URL] {
        let url = fileURL(for: book)
        return fileManager.fileExists(atPath: url.path) ? [book.fileFilename: url] : [:]
    }

    func restoreFromSync(_ book: DownloadedWebNovel, files: [String: URL]) async throws {
        try await loadIfNeeded()
        guard !books.contains(where: { $0.id == book.id }) else { return }
        guard let source = files[book.fileFilename] else { throw CocoaError(.fileReadNoSuchFile) }
        let destination = directory.appendingPathComponent("sync-\(UUID().uuidString).\(book.resolvedFileFormat.fileExtension)")
        let copied = try await syncFileCopier.copy(from: source, to: destination)
        let restored = DownloadedWebNovel(novel: book.novel, fileFilename: destination.lastPathComponent,
            downloadedAt: book.downloadedAt, translationSource: book.translationSource,
            downloadMode: book.downloadMode, fileFormat: book.fileFormat,
            downloadTranslations: book.downloadTranslations, downloadTranslationsMode: book.downloadTranslationsMode,
            downloadBilingualOrder: book.downloadBilingualOrder, downloadFilenameLanguage: book.downloadFilenameLanguage)
        do {
            try await commit { records in
                guard !records.contains(where: { $0.id == book.id }) else { throw CocoaError(.fileWriteFileExists) }
                records.insert(restored, at: 0)
            }
        } catch { await syncFileCopier.removeOwned([copied]); throw error }
    }

    func replaceFromSync(_ book: DownloadedWebNovel, files: [String: URL]) async throws {
        try await loadIfNeeded()
        guard let old = books.first(where: { $0.id == book.id }), let source = files[book.fileFilename] else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        guard book.downloadedAt >= old.downloadedAt else { throw WebNovelEPUBUpdateError.changed }
        let destination = directory.appendingPathComponent("sync-\(UUID().uuidString).\(book.resolvedFileFormat.fileExtension)")
        let copied = try await syncFileCopier.copy(from: source, to: destination)
        let replacement = DownloadedWebNovel(novel: book.novel, fileFilename: destination.lastPathComponent,
            downloadedAt: book.downloadedAt, translationSource: book.translationSource,
            downloadMode: book.downloadMode, fileFormat: book.fileFormat,
            downloadTranslations: book.downloadTranslations, downloadTranslationsMode: book.downloadTranslationsMode,
            downloadBilingualOrder: book.downloadBilingualOrder, downloadFilenameLanguage: book.downloadFilenameLanguage)
        let obsolete: [LibraryFileIdentity]
        do {
            if old.novel.isRemote, old.resolvedFileFormat == .epub, book.resolvedFileFormat == .epub {
                try await prepareEPUBUpdate(old, fileURL(for: old), destination)
            }
            try Task.checkCancellation()
            obsolete = try await commit { records in
                guard let index = records.firstIndex(where: { $0.id == book.id }), records[index] == old else {
                    throw CocoaError(.fileWriteUnknown)
                }
                records[index] = replacement
                return LibraryFileIdentity.obsolete(old, in: directory, remaining: records)
            }
        } catch { await syncFileCopier.removeOwned([copied]); throw error }
        await syncFileCopier.removeOwned(obsolete)
    }

}

private enum WebNovelMoveError: LocalizedError {
    case alreadyExists
    var errorDescription: String? {
        "网络小说中已经有这本书，请先处理已有书籍后再移动。原书和阅读进度已保留。"
    }
}
