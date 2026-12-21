// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum WebNovelEPUBUpdateError: LocalizedError {
    case unavailable, busy, changed, configurationRequired
    var errorDescription: String? {
        switch self {
        case .unavailable: "这本书不是可更新的网络小说 EPUB。"
        case .configurationRequired: "下载设置不完整，请先选择语言模式和译源。"
        case .busy: "这本小说正在下载，请稍后重试。"
        case .changed: "更新期间书籍已被删除、移动或替换，未覆盖当前书库，请重新操作。"
        }
    }
}

extension WebNovelDownloadMode {
    /// 旧单译源文件名与通用生成接口的规则不同，首次下载与更新必须一致。
    func legacyEPUBFilename(title: String, translationSource: NovelTranslationSource?) -> String {
        let safeTitle = title.replacingOccurrences(of: "[\\/|\\\\:*?\"<>]", with: "", options: .regularExpression)
        let translator = translationSource.map { "Y\($0.rawValue.prefix(1))." } ?? ""
        return "\(apiValue).\(translator)\(safeTitle).epub"
    }
}

/// 协调一次本地网络小说更新。复用 Store 的服务、文件队列和索引仓库，不持有界面状态。
/// App 按格式注入预提交检查和阅读状态承接，TXT 不经过 EPUB 校验。
@MainActor
struct UpdateWebNovel {
    let api: any NovelDownloadService
    let directory: URL
    let fileManager: FileManager
    let fileCopier: LocalLibraryFileCopier
    let repository: LocalLibraryRepository<DownloadedWebNovel>
    let prepareEPUBUpdate: (DownloadedWebNovel, URL, URL) async throws -> Void

    var prepareTXTUpdate: (URL, URL) async throws -> Void = { _, _ in }

    /// 在启动任务和展示进度前核对配置，旧记录缺少模式时必须等待用户选择。
    struct Request {
        let book: DownloadedWebNovel
        let providerID: String
        let novelID: String
        let selected: WebNovelEPUBUpdateConfiguration
        let generated: WebNovelFileDownload?

        init(_ book: DownloadedWebNovel, configuration: WebNovelEPUBUpdateConfiguration? = nil) throws {
            let generated = book.generatedFileDownload
            guard book.novel.isRemote, book.resolvedFileFormat == .epub || generated?.fileType == .txt,
                  let provider = book.novel.providerId, let novel = book.novel.novelId else {
                throw WebNovelEPUBUpdateError.unavailable
            }
            guard let selected = configuration ?? book.epubUpdateConfiguration, selected.isValid else {
                throw WebNovelEPUBUpdateError.configurationRequired
            }
            self.book = book
            self.providerID = provider
            self.novelID = novel
            self.selected = selected
            self.generated = generated
        }

        var filename: String {
            generated?.filename(chineseTitle: book.novel.title, japaneseTitle: book.novel.originalTitle)
                ?? selected.mode.legacyEPUBFilename(title: book.novel.title, translationSource: selected.effectiveSource)
        }

        func replacement(installed: URL?) -> DownloadedWebNovel {
            let format: WebNovelFileFormat = generated?.fileType == .txt ? .txt : .epub
            return DownloadedWebNovel(novel: book.novel, fileFilename: installed?.lastPathComponent ?? book.fileFilename,
                downloadedAt: installed == nil ? book.downloadedAt : Date(), translationSource: selected.effectiveSource,
                downloadMode: selected.mode, fileFormat: installed == nil ? book.fileFormat : format,
                downloadTranslations: book.downloadTranslations, downloadTranslationsMode: book.downloadTranslationsMode,
                downloadBilingualOrder: book.downloadBilingualOrder, downloadFilenameLanguage: book.downloadFilenameLanguage)
        }
    }

    /// 返回值仅表示文件内容是否变化。相同内容允许补齐旧配置，不刷新文件和同步时间。
    func run(_ request: Request, current: () -> DownloadedWebNovel?,
             progress: @escaping @MainActor (NovelFileTransferProgress) -> Void,
             publish: ([DownloadedWebNovel]) -> Void) async throws -> Bool {
        let book = request.book
        try Task.checkCancellation()
        let transaction = try LibraryFileTransaction(directory: directory, filename: request.filename, fileManager: fileManager)
        defer { transaction.finish() }
        let downloaded = transaction.downloadURL
        try await NovelFileTransferObservation.observe(progress) {
            if let generated = request.generated {
                try await api.downloadWebNovelFile(to: downloaded, providerId: request.providerID, novelId: request.novelID,
                    title: book.novel.title, japaneseTitle: book.novel.originalTitle, request: generated)
            } else {
                try await api.downloadWebNovelEPUB(to: downloaded, providerId: request.providerID, novelId: request.novelID,
                    title: book.novel.title, translationSource: request.selected.effectiveSource, mode: request.selected.mode)
            }
        }
        progress(.preparing)
        try Task.checkCancellation()
        let oldURL = directory.appendingPathComponent(book.fileFilename)
        let same = try await Task.detached(priority: .utility) {
            try FileContentHash.sha256(oldURL) == FileContentHash.sha256(downloaded)
        }.value
        guard current() == book else { throw WebNovelEPUBUpdateError.changed }
        try Task.checkCancellation()
        if same {
            if book.downloadMode != request.selected.mode || book.translationSource != request.selected.effectiveSource {
                try await replace(book, with: request.replacement(installed: nil), publish: publish)
            }
            return false
        }
        if request.generated?.fileType == .txt {
            try await prepareTXTUpdate(oldURL, downloaded)
        } else {
            try await prepareEPUBUpdate(book, oldURL, downloaded)
        }
        try Task.checkCancellation()
        let installed = try transaction.install(downloaded)
        let obsolete = try await replace(book, with: request.replacement(installed: installed), publish: publish)
        // 索引已经落盘，迟到的取消也不能触发新文件回滚。
        transaction.markCommitted()
        await fileCopier.removeOwned(obsolete)
        return true
    }

    @discardableResult
    private func replace(_ original: DownloadedWebNovel, with replacement: DownloadedWebNovel,
                         publish: ([DownloadedWebNovel]) -> Void) async throws -> [LibraryFileIdentity] {
        // 校验或等待提交时可能移出再导入同 ID 的书，必须在串行写入内核对完整快照。
        try await repository.update({ records in
            guard let index = records.firstIndex(where: { $0.id == original.id }), records[index] == original else {
                throw WebNovelEPUBUpdateError.changed
            }
            records[index] = replacement
            return LibraryFileIdentity.obsolete(original, in: directory, remaining: records)
        }, publish: publish)
    }
}
