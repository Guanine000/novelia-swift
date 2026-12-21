import Foundation

public struct Novel: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let title: String
    public let author: String
    /// 原书名（网络小说的原文标题）。服务端未提供或与 `title` 相同时为 nil。
    public let originalTitle: String?
    public let summary: String
    public let genres: [String]
    public let chapters: [NovelChapter]
    public let accent: NovelAccent
    public let providerId: String?
    public let novelId: String?
    /// 同一作品在文库（中文译本）里的 id；服务端未关联文库时为 nil。
    public let wenkuId: String?
    public let cloudFavoriteFolderID: String?
    public let translationChapterCounts: [NovelTranslationSource: Int]?
    /// 旧目录没有此字段，不能从自由文本简介推断连载状态。
    public let publicationType: String?
    public let totalCharacters: Int?

    public init(
        id: String,
        title: String,
        author: String,
        originalTitle: String? = nil,
        summary: String,
        genres: [String],
        chapters: [NovelChapter],
        accent: NovelAccent,
        providerId: String? = nil,
        novelId: String? = nil,
        wenkuId: String? = nil,
        cloudFavoriteFolderID: String? = nil,
        translationChapterCounts: [NovelTranslationSource: Int]? = nil,
        totalCharacters: Int? = nil,
        publicationType: String? = nil
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.originalTitle = originalTitle
        self.summary = summary
        self.genres = genres
        self.chapters = chapters
        self.accent = accent
        self.providerId = providerId
        self.novelId = novelId
        self.wenkuId = wenkuId
        self.cloudFavoriteFolderID = cloudFavoriteFolderID
        self.translationChapterCounts = translationChapterCounts
        self.totalCharacters = totalCharacters
        self.publicationType = publicationType
    }

    public var isRemote: Bool { providerId != nil && novelId != nil }

    /// 仅当原书名存在且与展示标题不同时返回，供详情页决定是否显示「原名」一行。
    public var distinctOriginalTitle: String? {
        guard let originalTitle = originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !originalTitle.isEmpty,
              originalTitle != title else { return nil }
        return originalTitle
    }

    public func settingCloudFavoriteFolder(_ folderID: String?) -> Novel {
        Novel(
            id: id,
            title: title,
            author: author,
            originalTitle: originalTitle,
            summary: summary,
            genres: genres,
            chapters: chapters,
            accent: accent,
            providerId: providerId,
            novelId: novelId,
            wenkuId: wenkuId,
            cloudFavoriteFolderID: folderID,
            translationChapterCounts: translationChapterCounts,
            totalCharacters: totalCharacters,
            publicationType: publicationType
        )
    }
}

extension Novel {
    /// 离线目录和下载恢复只保存元数据，正文及多译源段落由阅读缓存独立持有。
    var catalogOnly: Novel {
        let lightweightChapters = self.chapters.map { chapter in
            NovelChapter(
                id: chapter.id,
                title: chapter.title,
                originalText: "",
                translatedText: "",
                originalTitle: chapter.originalTitle,
                volumeTitle: chapter.volumeTitle,
                originalVolumeTitle: chapter.originalVolumeTitle,
                updatedAt: chapter.updatedAt
            )
        }
        return Novel(
            id: self.id,
            title: self.title,
            author: self.author,
            originalTitle: self.originalTitle,
            summary: self.summary,
            genres: self.genres,
            chapters: lightweightChapters,
            accent: self.accent,
            providerId: self.providerId,
            novelId: self.novelId,
            wenkuId: self.wenkuId,
            cloudFavoriteFolderID: self.cloudFavoriteFolderID,
            translationChapterCounts: self.translationChapterCounts,
            totalCharacters: self.totalCharacters,
            publicationType: self.publicationType
        )
    }
}

public struct NovelChapter: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let title: String
    /// 网站目录的原文标题；旧索引缺少时为nil，用于网络EPUB原文/译文目录对照。
    public let originalTitle: String?
    /// 网站目录中的卷/分组标题；只用于网络EPUB目录对应，历史记录可缺省。
    public let volumeTitle: String?
    public let originalVolumeTitle: String?
    /// 网站目录返回的章节发布／更新时间戳（秒级 Unix 时间戳）；旧缓存或无日期来源为 nil。
    public let updatedAt: Int64?
    public let originalText: String
    public let translatedText: String
    public let bilingualParagraphs: [NovelBilingualParagraph]?
    public let translationsBySource: [NovelTranslationSource: [String]]?

    public init(
        id: String,
        title: String,
        originalText: String,
        translatedText: String,
        bilingualParagraphs: [NovelBilingualParagraph]? = nil,
        translationsBySource: [NovelTranslationSource: [String]]? = nil,
        originalTitle: String? = nil,
        volumeTitle: String? = nil,
        originalVolumeTitle: String? = nil,
        updatedAt: Int64? = nil
    ) {
        self.id = id
        self.title = title
        self.originalTitle = originalTitle
        self.volumeTitle = volumeTitle
        self.originalVolumeTitle = originalVolumeTitle
        self.updatedAt = updatedAt
        self.originalText = originalText
        self.translatedText = translatedText
        self.bilingualParagraphs = bilingualParagraphs
        self.translationsBySource = translationsBySource
    }

    public func translation(for source: NovelTranslationSource) -> [String]? {
        translationsBySource?[source]
    }

    /// 章节更新日期（`yyyy-MM-dd`）；兼容秒级与毫秒级时间戳，无效或缺失时返回 nil。
    public var formattedUpdateDate: String? {
        guard let updatedAt, updatedAt > 0 else { return nil }
        let seconds = updatedAt >= 10_000_000_000 ? Double(updatedAt) / 1_000.0 : Double(updatedAt)
        let date = Date(timeIntervalSince1970: seconds)
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard let year = comps.year, let month = comps.month, let day = comps.day else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}

public enum NovelTranslationSource: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case youdao
    case gpt
    case sakura

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .youdao: "有道"
        case .gpt: "GPT"
        case .sakura: "Sakura"
        }
    }
}

/// 生成的网络小说下载文件包含的语言内容。
public enum WebNovelDownloadMode: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case original
    case translated
    case bilingual

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .original: "原文"
        case .translated: "译文"
        case .bilingual: "双语"
        }
    }

    /// Novelia 文件生成接口接受的模式值。
    public var apiValue: String {
        switch self {
        case .original: "jp"
        case .translated: "zh"
        // 文件生成 API 显式区分双语排列顺序。
        case .bilingual: "jp-zh"
        }
    }
}

public struct NovelBilingualParagraph: Hashable, Codable, Sendable {
    public let original: String
    public let translation: String

    public init(original: String, translation: String) {
        self.original = original
        self.translation = translation
    }
}

/// 在线双语阅读的段内顺序；仅改变展示顺序，不交换语言身份和颜色。
public enum ReaderBilingualOrder: String, CaseIterable, Identifiable, Sendable {
    case originalFirst
    case translationFirst

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .originalFirst: "原文在前"
        case .translationFirst: "译文在前"
        }
    }

    public func ordered<Value>(original: Value, translation: Value) -> [Value] {
        self == .originalFirst ? [original, translation] : [translation, original]
    }
}

public enum NovelAccent: String, Hashable, Codable, Sendable {
    case plum
    case ocean
    case moss
}

public enum ReaderMode: String, CaseIterable, Identifiable, Sendable {
    case original
    case translated
    case bilingual

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .original: "原文"
        case .translated: "译文"
        case .bilingual: "双语"
        }
    }
}

/// 官网正文插图标记。只识别段首四个字符 `<图片>`，其余内容当作地址；非 HTTPS 不当作插图。
public enum ChapterIllustration {
    public static let marker = "<图片>"
    /// Pixiv 图床。只有这个主机在 HTTPS 443 上需要 Referer，其他图床不要带。
    public static let pixivHost = "i.pximg.net"
    public static let pixivReferer = "https://www.pixiv.net/"

    /// 段首是官方标记且余下部分是无用户信息的 HTTPS 地址时返回该地址。
    public static func httpsURL(in paragraph: String) -> URL? {
        guard paragraph.hasPrefix(marker) else { return nil }
        let remainder = paragraph.dropFirst(marker.count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: String(remainder)),
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return url
    }

    /// `i.pximg.net` 的默认 443 端口才返回 Pixiv Referer。
    public static func referer(for url: URL) -> String? {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == pixivHost,
              url.port == nil || url.port == 443 else { return nil }
        return pixivReferer
    }
}

/// 官网下载文件名使用中文标题还是日文标题。
public enum WebNovelFilenameLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case chinese = "zh"
    case japanese = "jp"

    public var id: String { rawValue }
    public var title: String { self == .chinese ? "中文文件名" : "日文文件名" }
}

/// 双语文件的段落顺序，对应官网 `zh-jp`（中日）和 `jp-zh`（日中）。
public enum WebNovelBilingualFileOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    case chineseThenJapanese = "zh-jp"
    case japaneseThenChinese = "jp-zh"

    public var id: String { rawValue }
    public var title: String { self == .chineseThenJapanese ? "中日" : "日中" }
}

/// 多译源打包方式，查询值与官网 `translationsMode` 相同。
public enum WebNovelTranslationsPackaging: String, Codable, CaseIterable, Identifiable, Sendable {
    case priority
    case parallel

    public var id: String { rawValue }
    public var title: String { self == .priority ? "优先" : "并列" }
}

/// 官网文件接口的 EPUB／TXT 选择。书库记录仍使用 `WebNovelFileFormat`。
public enum WebNovelGeneratedFileKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case epub
    case txt

    public var id: String { rawValue }
    public var title: String { self == .epub ? "EPUB" : "TXT" }
}

/// 官网 `/novel/{provider}/{id}/file` 的生成参数。旧的单译源 EPUB 调用仍走 `legacy`。
public struct WebNovelFileDownload: Equatable, Hashable, Codable, Sendable {
    public var mode: WebNovelDownloadMode
    public var translations: [NovelTranslationSource]
    public var translationsMode: WebNovelTranslationsPackaging
    public var bilingualOrder: WebNovelBilingualFileOrder
    public var fileType: WebNovelGeneratedFileKind
    public var filenameLanguage: WebNovelFilenameLanguage

    public init(mode: WebNovelDownloadMode, translations: [NovelTranslationSource],
                translationsMode: WebNovelTranslationsPackaging, bilingualOrder: WebNovelBilingualFileOrder,
                fileType: WebNovelGeneratedFileKind, filenameLanguage: WebNovelFilenameLanguage) {
        self.mode = mode
        self.translations = translations
        self.translationsMode = translationsMode
        self.bilingualOrder = bilingualOrder
        self.fileType = fileType
        self.filenameLanguage = filenameLanguage
    }

    /// 与改动前的 iOS 请求一致：双语为并列、日中顺序，其余为优先，EPUB，中文文件名。
    public static func legacy(mode: WebNovelDownloadMode, translationSource: NovelTranslationSource?) -> Self {
        WebNovelFileDownload(
            mode: mode,
            translations: mode == .original ? [] : (translationSource.map { [$0] } ?? []),
            translationsMode: mode == .bilingual ? .parallel : .priority,
            bilingualOrder: .japaneseThenChinese,
            fileType: .epub,
            filenameLanguage: .chinese
        )
    }

    public var isValid: Bool { mode == .original || !translations.isEmpty }

    public var effectiveTranslations: [NovelTranslationSource] {
        mode == .original ? [] : translations
    }

    /// 官网 `mode` 查询值。原文为 `jp`，译文为 `zh`，双语使用所选顺序。
    public var apiMode: String {
        switch mode {
        case .original: "jp"
        case .translated: "zh"
        case .bilingual: bilingualOrder.rawValue
        }
    }

    public func displayTitle(chineseTitle: String, japaneseTitle: String?) -> String {
        let chinese = chineseTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let japanese = japaneseTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch filenameLanguage {
        case .japanese:
            if let japanese, !japanese.isEmpty { return japanese }
            return chinese
        case .chinese:
            if !chinese.isEmpty { return chinese }
            return japanese ?? chinese
        }
    }

    public func filename(chineseTitle: String, japaneseTitle: String?) -> String {
        let safeTitle = Self.sanitized(displayTitle(chineseTitle: chineseTitle, japaneseTitle: japaneseTitle))
        let sources = effectiveTranslations
        let translatorToken = apiMode == "jp" || sources.isEmpty
            ? nil
            : (translationsMode == .parallel ? "B" : "Y") + sources.map { String($0.rawValue.prefix(1)) }.joined()
        return [apiMode, translatorToken, safeTitle, fileType.rawValue].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ".")
    }

    public func queryItems(chineseTitle: String, japaneseTitle: String?) -> [URLQueryItem] {
        var items = [
            URLQueryItem(name: "mode", value: apiMode),
            URLQueryItem(name: "translationsMode", value: translationsMode.rawValue),
            URLQueryItem(name: "type", value: fileType.rawValue),
            URLQueryItem(name: "filename", value: filename(chineseTitle: chineseTitle, japaneseTitle: japaneseTitle))
        ]
        for source in effectiveTranslations {
            items.append(URLQueryItem(name: "translations", value: source.rawValue))
        }
        return items
    }

    /// 与官网 `createFileUrl` 相同的文件名清理。
    public static func sanitized(_ title: String) -> String {
        title.replacingOccurrences(of: "[/|\\\\:*?\"<>]", with: "", options: .regularExpression)
    }
}

/// 作品评论的修改窗口与作者身份。编辑和删除都使用约 20 分钟，管理员不受窗口限制。
public enum NovelCommentModeration {
    public static let editWindow: TimeInterval = 20 * 60

    /// 与安卓版 `nobYoQ/novelia` 一致的不可用评论状态文案：`0` 正常，`2` 已删除，其余非 `0`（如 `1`）已隐藏。
    public static func unavailableLabel(forStatus status: Int) -> String? {
        switch status {
        case 0: nil
        case 2: "该评论已删除"
        default: "该评论已隐藏"
        }
    }

    /// 不可用评论（`status != 0`）仅在开启隐藏开关时过滤。
    public static func isCommentVisible(status: Int, hideUnavailable: Bool) -> Bool {
        !hideUnavailable || status == 0
    }

    public static func canModify(authorID: Int, createdAt: Date, viewerUserID: Int?, viewerRole: String?, now: Date = Date()) -> Bool {
        if viewerRole == "admin" { return true }
        guard let viewerUserID, viewerUserID == authorID else { return false }
        let elapsed = now.timeIntervalSince(createdAt)
        return elapsed >= 0 && elapsed < editWindow
    }

    /// 共享日期解析与格式化器缓存，避免评论列表渲染或批量解码时反复创建昂贵的 Formatter 实例。
    private final class DateFormatters: @unchecked Sendable {
        static let shared = DateFormatters()
        private let lock = NSLock()
        private let fractionalISO: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()
        private let plainISO: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return formatter
        }()
        private let display: DateFormatter = {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return formatter
        }()

        func parseISO8601(_ normalized: String) -> Date? {
            lock.lock()
            defer { lock.unlock() }
            if let date = fractionalISO.date(from: normalized) { return date }
            return plainISO.date(from: normalized)
        }

        func formatDisplay(_ date: Date, timeZone: TimeZone) -> String {
            lock.lock()
            defer { lock.unlock() }
            if display.timeZone != timeZone {
                display.timeZone = timeZone
            }
            return display.string(from: date)
        }
    }

    public static func createdDate(from text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = normalizeISO8601(trimmed)
        return DateFormatters.shared.parseISO8601(normalized)
    }

    /// 将服务端时间戳格式化为 `yyyy-MM-dd HH:mm:ss`；解析失败时原样返回。
    public static func displayTimestamp(from text: String, timeZone: TimeZone = .current) -> String {
        guard let date = createdDate(from: text) else { return text }
        return DateFormatters.shared.formatDisplay(date, timeZone: timeZone)
    }

    /// 兼容空格分隔、微秒/纳秒小数、短时区偏移（`+00`/`+0800`）与缺省时区（按 UTC 处理）。
    private static func normalizeISO8601(_ raw: String) -> String {
        let chars = Array(raw)
        guard chars.count >= 19,
              chars[4] == "-", chars[7] == "-",
              chars[10] == "T" || chars[10] == "t" || chars[10] == " ",
              chars[13] == ":", chars[16] == ":" else {
            return raw
        }
        let datePart = String(chars[0..<10])
        let timePart = String(chars[11..<19])
        var index = 19
        var fracPart = ""
        if index < chars.count, chars[index] == "." {
            index += 1
            let start = index
            while index < chars.count, chars[index].isASCII, chars[index].isNumber {
                index += 1
            }
            if index > start {
                // 截断至毫秒，避免旧版 iOS 的 ISO8601DateFormatter 拒收微秒/纳秒位数。
                fracPart = "." + String(chars[start..<min(index, start + 3)])
            }
        }
        let tz = String(chars[index...])
        let tzPart: String
        if tz.isEmpty || tz == "Z" || tz == "z" {
            tzPart = "Z"
        } else if tz.first == "+" || tz.first == "-" {
            if tz.count == 3 {
                tzPart = tz + ":00"
            } else if tz.count == 5, !tz.contains(":") {
                tzPart = String(tz.prefix(3)) + ":" + String(tz.suffix(2))
            } else {
                tzPart = tz
            }
        } else {
            return raw
        }
        return "\(datePart)T\(timePart)\(fracPart)\(tzPart)"
    }
}

/// 从小说或论坛访问令牌读取展示用声明。授权仍由服务器校验。
public struct NoveliaAccountClaims: Equatable, Sendable {
    public var username: String
    public var role: String?
    public var userID: Int?
    public var createdAt: Date?

    public static func parse(_ token: String) -> NoveliaAccountClaims? {
        let segments = token.split(separator: ".")
        guard segments.count >= 2 else { return nil }
        var payload = String(segments[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = payload.count % 4
        if remainder != 0 { payload += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: payload),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let subject = object["sub"] as? String, !subject.isEmpty else { return nil }
        let userID = (object["uid"] as? NSNumber)?.intValue
        let createdAt = (object["crat"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        return NoveliaAccountClaims(username: subject, role: object["role"] as? String, userID: userID, createdAt: createdAt)
    }
}

/// API 适配与界面共用的来源显示信息；展示名称不依赖具体客户端。
public enum NovelProviderMetadata {
    public static func name(_ id: String) -> String {
        switch id {
        case "kakuyomu": "Kakuyomu"
        case "syosetu": "成为小说家吧"
        case "novelup": "Novelup"
        case "hameln": "Hameln"
        case "pixiv": "Pixiv"
        case "alphapolis": "Alphapolis"
        default: id
        }
    }
}
