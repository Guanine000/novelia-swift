import Foundation

// 本机书库保存的书籍记录。书库索引（library.json）与 WebDAV 清单都直接编码这些类型，
// 新增字段须为可选，使旧版索引和清单仍可解码。

enum WebNovelFileFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case epub
    case txt

    var id: String { rawValue }
    var title: String { self == .epub ? "EPUB" : "TXT" }
    var fileExtension: String { rawValue }
}

/// 网站更新的明确配置；旧记录缺字段时不推断模式，必须由用户确认。
struct WebNovelEPUBUpdateConfiguration: Equatable, Sendable {
    let mode: WebNovelDownloadMode
    let translationSource: NovelTranslationSource?
    var isValid: Bool { mode == .original || translationSource != nil }
    var effectiveSource: NovelTranslationSource? { mode == .original ? nil : translationSource }
}

struct DownloadedWebNovel: Codable, Identifiable, Hashable, Sendable {
    let novel: Novel
    let fileFilename: String
    let downloadedAt: Date
    let translationSource: NovelTranslationSource?
    /// 使用可选字段，使选择语言模式之前创建的索引仍可读取。
    let downloadMode: WebNovelDownloadMode?
    /// 使用可选字段，使旧版应用创建的书库索引仍可读取。
    let fileFormat: WebNovelFileFormat?
    /// 多译源、顺序和文件名语言。全部缺省时表示沿用旧的单译源 EPUB 请求。
    let downloadTranslations: [NovelTranslationSource]?
    let downloadTranslationsMode: WebNovelTranslationsPackaging?
    let downloadBilingualOrder: WebNovelBilingualFileOrder?
    let downloadFilenameLanguage: WebNovelFilenameLanguage?

    init(novel: Novel, fileFilename: String, downloadedAt: Date,
         translationSource: NovelTranslationSource?, downloadMode: WebNovelDownloadMode?,
         fileFormat: WebNovelFileFormat?,
         downloadTranslations: [NovelTranslationSource]? = nil,
         downloadTranslationsMode: WebNovelTranslationsPackaging? = nil,
         downloadBilingualOrder: WebNovelBilingualFileOrder? = nil,
         downloadFilenameLanguage: WebNovelFilenameLanguage? = nil) {
        self.novel = novel
        self.fileFilename = fileFilename
        self.downloadedAt = downloadedAt
        self.translationSource = translationSource
        self.downloadMode = downloadMode
        self.fileFormat = fileFormat
        self.downloadTranslations = downloadTranslations
        self.downloadTranslationsMode = downloadTranslationsMode
        self.downloadBilingualOrder = downloadBilingualOrder
        self.downloadFilenameLanguage = downloadFilenameLanguage
    }

    var id: String { novel.id }
    var resolvedFileFormat: WebNovelFileFormat {
        fileFormat ?? (fileFilename.lowercased().hasSuffix(".txt") ? .txt : .epub)
    }
    var epubUpdateConfiguration: WebNovelEPUBUpdateConfiguration? {
        guard let downloadMode else { return nil }
        let value = WebNovelEPUBUpdateConfiguration(mode: downloadMode, translationSource: translationSource)
        return value.isValid ? value : nil
    }
    var resolvedDownloadMode: WebNovelDownloadMode {
        downloadMode ?? (translationSource == nil ? .original : .translated)
    }

    /// 新下载记下的完整生成参数。旧记录返回 nil，更新时继续使用原来的单译源 EPUB 请求。
    var generatedFileDownload: WebNovelFileDownload? {
        guard downloadTranslations != nil || downloadTranslationsMode != nil
                || downloadBilingualOrder != nil || downloadFilenameLanguage != nil
                || resolvedFileFormat == .txt else { return nil }
        guard let downloadMode else { return nil }
        let sources = downloadTranslations ?? (translationSource.map { [$0] } ?? [])
        let request = WebNovelFileDownload(
            mode: downloadMode,
            translations: downloadMode == .original ? [] : sources,
            translationsMode: downloadTranslationsMode ?? (downloadMode == .bilingual ? .parallel : .priority),
            bilingualOrder: downloadBilingualOrder ?? .japaneseThenChinese,
            fileType: resolvedFileFormat == .txt ? .txt : .epub,
            filenameLanguage: downloadFilenameLanguage ?? .chinese
        )
        return request.isValid ? request : nil
    }

    enum CodingKeys: String, CodingKey {
        case novel, fileFilename, downloadedAt, translationSource, downloadMode, fileFormat
        case downloadTranslations, downloadTranslationsMode, downloadBilingualOrder, downloadFilenameLanguage
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        novel = try values.decode(Novel.self, forKey: .novel)
        fileFilename = try values.decode(String.self, forKey: .fileFilename)
        downloadedAt = try values.decode(Date.self, forKey: .downloadedAt)
        translationSource = try values.decodeIfPresent(NovelTranslationSource.self, forKey: .translationSource)
        downloadMode = try values.decodeIfPresent(WebNovelDownloadMode.self, forKey: .downloadMode)
        fileFormat = try values.decodeIfPresent(WebNovelFileFormat.self, forKey: .fileFormat)
        downloadTranslations = try values.decodeIfPresent([NovelTranslationSource].self, forKey: .downloadTranslations)
        downloadTranslationsMode = try values.decodeIfPresent(WebNovelTranslationsPackaging.self, forKey: .downloadTranslationsMode)
        downloadBilingualOrder = try values.decodeIfPresent(WebNovelBilingualFileOrder.self, forKey: .downloadBilingualOrder)
        downloadFilenameLanguage = try values.decodeIfPresent(WebNovelFilenameLanguage.self, forKey: .downloadFilenameLanguage)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(novel, forKey: .novel)
        try values.encode(fileFilename, forKey: .fileFilename)
        try values.encode(downloadedAt, forKey: .downloadedAt)
        try values.encodeIfPresent(translationSource, forKey: .translationSource)
        try values.encodeIfPresent(downloadMode, forKey: .downloadMode)
        try values.encodeIfPresent(fileFormat, forKey: .fileFormat)
        try values.encodeIfPresent(downloadTranslations, forKey: .downloadTranslations)
        try values.encodeIfPresent(downloadTranslationsMode, forKey: .downloadTranslationsMode)
        try values.encodeIfPresent(downloadBilingualOrder, forKey: .downloadBilingualOrder)
        try values.encodeIfPresent(downloadFilenameLanguage, forKey: .downloadFilenameLanguage)
    }
}

struct LocalWenkuEPUB: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var title: String
    let filename: String
    let addedAt: Date
    var lastLocatorJSON: String? = nil
    var bookDescription: String? = nil
    var author: String? = nil
    var coverFilename: String? = nil
    var metadataLoaded: Bool? = nil
    var fileFormat: WebNovelFileFormat? = nil
    var sourceWebNovel: DownloadedWebNovel? = nil
    /// 用户在书库中修改书名、作者、简介或封面的时间；为 nil 表示仍是导入时读出的信息。
    /// 同一文件版本在设备间按此时间合并这些信息，不改动书籍文件。
    var metadataUpdatedAt: Date? = nil
    var parentWenkuID: String? = nil
    var parentWenkuTitle: String? = nil
    var volumeID: String? = nil
    /// 区分明确解除关联与旧客户端尚不认识关联字段。
    var wenkuAssociationUpdatedAt: Date? = nil
    var resolvedFileFormat: WebNovelFileFormat {
        fileFormat ?? (filename.lowercased().hasSuffix(".txt") ? .txt : .epub)
    }
}
