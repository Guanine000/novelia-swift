import Foundation

/// 多个页面读写的 UserDefaults 键。这些字符串已经存储在用户设备上，
/// 因此不能更改；`SettingsKeysTests` 会验证它们保持不变。
/// 仅供单个存储使用的键（阅读背景、标签屏蔽、收藏与历史缓存、
/// TXT 规则、EPUB 阅读器样式）仍由对应存储内部管理。
enum SettingsKey {
    static let annotationCustomColorHex = "reader.annotation.lastCustomColorHex"
    static let annotationFavoriteColors = "reader.annotation.favoriteColors"
    static let annotationColor = "reader.annotation.lastColor"
    static let annotationStyle = "reader.annotation.lastStyle"
    static let readerFontSize = "readerFontSize"
    static let readerAppearance = "readerAppearance"
    static let readerMode = "readerMode"
    static let readerBilingualOrder = "readerBilingualOrder"
    /// 在线滚动阅读是否把正文插图收成“插图（点击展开）”。默认展开。只存在本机。
    static let readerFoldIllustrations = "reader.foldIllustrations.v1"
    static let readerTranslationSource = "readerTranslationSource"
    /// 在线小说与 TXT 使用 YueduCoreText 分页代替滚动（默认关闭）。
    static let readerPagedText = "readerPagedText"
    /// 原生分页的仿真翻页偏好，仅存本机；默认保留跟手平移。
    static let readerNativePageCurl = "reader.nativePageCurl.v1"
    static let readerReadiumPageCurl = "reader.readiumPageCurl.v1"
    /// 分页阅读器点击翻页热区模式，仅存本机；默认标准左中右。
    static let readerTapZoneMode = "reader.tapZoneMode.v1"
    /// 工具栏隐藏时底栏是否显示电量、时间与进度百分比，均默认 true，仅存本机。
    static let readerFooterShowsBattery = "reader.footer.battery.v1"
    static let readerFooterShowsTime = "reader.footer.time.v1"
    static let readerFooterShowsProgress = "reader.footer.progress.v1"
    /// EPUB 使用 Readium（WKWebView）阅读器代替 YueduCoreText。
    static let readerEPUBReadium = "readerEPUBReadium"
    /// Readium 打开 EPUB 时去掉书内脚本（默认关闭，照常执行）；YueduCoreText 始终不执行书内脚本。
    static let readerEPUBDisablesScripts = "readerEPUBDisablesScripts"
    /// Readium 页面四周何时跟随书籍底色，值为 `ReaderBookBackgroundFollow` 原始值。
    static let readerBookBackgroundFollow = "readerBookBackgroundFollow"
    static let appThemeColor = "appThemeColor"
    static let appThemeCustomHex = "appThemeCustomHex"
    /// 界面底色预设，值为 `AppPaperStyle` 原始值；只影响浅色模式，本机保存不参与同步。
    static let appPaperStyle = "appPaperStyle"
    /// 深色模式使用纯黑（OLED）底色；仅影响深色模式，本机保存不参与同步。
    static let appDarkOLED = "appDarkOLED"
    /// 书库阅读状态（想读/在读/读过/搁置）是否随阅读进度自动识别与流转；默认关闭，本机保存不参与同步。
    static let libraryAutoReadingStatus = "library.autoReadingStatus.v1"
    /// 自动识别开启时，在读书籍超过多少天未阅读自动转为搁置（0 表示关闭自动搁置，默认 30）。
    static let libraryAutoOnHoldDays = "library.autoReadingStatus.onHoldDays.v1"
    /// 单书封面显示模式（`[bookKey: LibraryBookCoverFitMode.rawValue]`），仅存本机，不参与 WebDAV 同步。
    static let libraryCoverFitModes = "library.coverFitModes.v1"
    /// 导入本地 EPUB 时是否执行轻量结构体检并在发现问题时弹窗询问修复；默认开启，仅存本机。
    static let libraryAutoInspectEPUBOnImport = "library.autoInspectEPUBOnImport.v1"
    /// 朗读偏好，只存本机，不参与 WebDAV 同步；`SpeechSettingsStore` 负责读写与旧值兼容。
    enum Speech {
        static let edgeVoiceCatalog = "speech.edgeVoiceCatalog.v1"
        static let volume = "speech.volume.v1"
        static let pitch = "speech.pitch.v1"
        static let edgePrefetchEnabled = "speech.edgePrefetchEnabled.v1"
        static let edgeVoiceIdentifier = "speech.edgeVoice.v1"
        static let edgeConsent = "speech.edgeConsent.v1"
        static let voiceIdentifier = "speech.voice.v1"
        static let rate = "speech.rate.v1"
        static let followsReadingPosition = "speech.follow.v1"
        static let highlightsSpokenText = "speech.highlight.v1"
        /// 本地自动路由或已获同意的云端引擎；保留旧 rawValue。
        static let preferredEngine = "speech.engine.v1"
        /// 定时停止分钟数，0 表示关闭。
        static let sleepTimerMinutes = "speech.sleepTimer.v1"
        /// 上次收听位置（按书），供重启后继续听；键值为前缀加书籍身份。
        static let resumePointPrefix = "speech.resume.v1."
    }

    /// 是否在论坛与作品评论中隐藏已删除或已隐藏的评论（一级评论不可用时连同回复一起隐藏）；默认关闭，仅存本机。
    static let communityHideUnavailableComments = "community.hideUnavailableComments.v1"
    /// 论坛本地浏览记录（`[ForumBrowseHistoryItem]` JSON，最多保留 200 条）；仅存本机，不参与 WebDAV 同步。
    static let communityBrowseHistory = "community.browseHistory.v1"

    /// 是否对 Novelia 原站域名（n/auth/forum.novelia.cc）启用 ECH（加密 SNI）与 DoH 解析；默认关闭，仅存本机。
    static let networkECHEnabled = "network.ech.enabled.v1"
    /// 自定义 DoH 节点列表（换行分隔的 https:// 地址；空字符串表示使用内置默认节点），仅存本机。
    static let networkECHCustomDoH = "network.ech.customDoH.v1"

    /// 阅读期间阻止自动锁屏（屏幕常亮）；默认关闭，仅阅读器前台生效。
    static let readerKeepScreenOn = "readerKeepScreenOn"
    static let noteRecoveryDays = "reader.noteRecoveryDays.v1"
    static let readerShortcuts = "reader.shortcuts.v1"
    static let autoReadSpeed = "reader.autoRead.speed"
    static let autoReadInterval = "reader.autoRead.interval"
    static let autoReadMinutes = "reader.autoRead.minutes"
    /// 底栏页面顺序，以逗号分隔的 `AppTab` 原始值保存。
    static let tabBarOrder = "tabBar.order"
    /// 启动时打开的页面：`AppTab` 原始值，或 `last` 表示上次使用的页面。
    static let tabBarLaunch = "tabBar.launch"
    /// 上次使用的底栏页面，仅在启动页面设为“上次使用”时读取。
    static let tabBarLastSelected = "tabBar.lastSelected"
    /// 导入的 EPUB 阅读器字体，以 `[hash: SyncedImportedFont]` 形式参与 WebDAV 同步。
    static let importedFontSync = "readerFonts.sync.v1"

    /// 下载偏好，只存本机，不参与 WebDAV 同步。
    enum Download {
        static let chapterPrefetch = "download.chapterPrefetch.v1"
        static let webNovelPreferences = "download.webNovel.preferences.v1"
        static let wenkuPreferences = "download.wenku.preferences.v1"
    }

    static func bookmarks(novelID: String) -> String { "bookmarks.\(novelID)" }

    enum WebDAV {
        static let enabled = "webdav.enabled"
        static let address = "webdav.address"
        static let username = "webdav.username"
        static let syncBooks = "webdav.syncBooks"
        static let syncTags = "webdav.syncTags"
        static let syncBackgrounds = "webdav.syncBackgrounds"
        static let syncCharacters = "webdav.syncCharacters"
        static let syncFonts = "webdav.syncFonts"
        static let syncStatistics = "webdav.syncStatistics"
        /// 自动同步开关，默认关闭；已有用户保持手动同步。
        static let autoSync = "webdav.autoSync"
        /// 自动同步的 `WebDAVAutoSyncState`（JSON）。
        static let autoSyncState = "webdav.autoSync.state.v1"
        /// 已确认存在的同步目录 `["用户名@地址"]`，见 `WebDAVFolderCache`。
        static let preparedFolders = "webdav.preparedFolders.v1"
        /// 阅读统计同步缓存 `ReadingStatisticsSyncCache`（JSON）。
        static let statisticsCache = "webdav.statistics.cache.v1"
        /// 本机文件的内容哈希缓存 `[文件身份: SHA-256]`，见 `WebDAVFileHash.identity`。
        static let fileHashes = "webdav.fileHashes.v1"
        /// 最近一次内容同步发现不提供 ETag 的服务器地址；用于在设置页提示，换用支持的服务器后清除。
        static let manifestWithoutETag = "webdav.manifestWithoutETag"
    }
}

/// 在线或已下载网络小说最近阅读的章节，按小说分别保存为
/// `progress.<id>`（章节序号）和 `progressTime.<id>`（最近一次同步合并时间）。
struct ReadingProgressStore {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func chapterKey(novelID: String) -> String { "progress.\(novelID)" }
    static func timeKey(novelID: String) -> String { "progressTime.\(novelID)" }

    /// 小说从未打开时为 `nil`。
    func chapterIndex(novelID: String) -> Int? {
        defaults.object(forKey: Self.chapterKey(novelID: novelID)) == nil
            ? nil : defaults.integer(forKey: Self.chapterKey(novelID: novelID))
    }

    func updatedAt(novelID: String) -> Date? {
        defaults.object(forKey: Self.timeKey(novelID: novelID)) as? Date
    }

    func save(chapterIndex: Int, updatedAt: Date, novelID: String) {
        defaults.set(chapterIndex, forKey: Self.chapterKey(novelID: novelID))
        defaults.set(updatedAt, forKey: Self.timeKey(novelID: novelID))
    }
}

/// 网络小说下载面板的语言选项。
public enum WebNovelDownloadLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case original, chinese, chineseThenJapanese, japaneseThenChinese

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .original: "原文"
        case .chinese: "中文"
        case .chineseThenJapanese: "中日"
        case .japaneseThenChinese: "日中"
        }
    }

    public var mode: WebNovelDownloadMode {
        switch self {
        case .original: .original
        case .chinese: .translated
        case .chineseThenJapanese, .japaneseThenChinese: .bilingual
        }
    }

    public var order: WebNovelBilingualFileOrder {
        self == .japaneseThenChinese ? .japaneseThenChinese : .chineseThenJapanese
    }
}

/// 网络小说下载面板的本机记忆偏好；仅存本机，不参与 WebDAV 同步。
public struct WebNovelDownloadPreferences: Equatable, Codable, Sendable {
    public var language: WebNovelDownloadLanguage
    public var translations: [NovelTranslationSource]
    public var translationsMode: WebNovelTranslationsPackaging
    public var fileType: WebNovelGeneratedFileKind
    public var filenameLanguage: WebNovelFilenameLanguage

    public static let `default` = WebNovelDownloadPreferences(
        language: .chineseThenJapanese,
        translations: NovelTranslationSource.allCases,
        translationsMode: .priority,
        fileType: .epub,
        filenameLanguage: .chinese
    )

    public init(language: WebNovelDownloadLanguage,
                translations: [NovelTranslationSource],
                translationsMode: WebNovelTranslationsPackaging,
                fileType: WebNovelGeneratedFileKind,
                filenameLanguage: WebNovelFilenameLanguage) {
        self.language = language
        self.translations = translations
        self.translationsMode = translationsMode
        self.fileType = fileType
        self.filenameLanguage = filenameLanguage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = Self.default
        language = try c.decodeIfPresent(WebNovelDownloadLanguage.self, forKey: .language) ?? fallback.language
        translations = try c.decodeIfPresent([NovelTranslationSource].self, forKey: .translations) ?? fallback.translations
        translationsMode = try c.decodeIfPresent(WebNovelTranslationsPackaging.self, forKey: .translationsMode) ?? fallback.translationsMode
        fileType = try c.decodeIfPresent(WebNovelGeneratedFileKind.self, forKey: .fileType) ?? fallback.fileType
        filenameLanguage = try c.decodeIfPresent(WebNovelFilenameLanguage.self, forKey: .filenameLanguage) ?? fallback.filenameLanguage
    }

    /// 作品无译文时仅允许原文；有译文时恢复用户上次选择。
    public func resolvedLanguage(availableSources: [NovelTranslationSource]) -> WebNovelDownloadLanguage {
        availableSources.isEmpty ? .original : language
    }

    /// 按用户记忆的顺序过滤当前作品可用的译源；若无交集则回退为当前作品全部可用译源。
    public func resolvedTranslations(availableSources: [NovelTranslationSource]) -> [NovelTranslationSource] {
        var seen = Set<NovelTranslationSource>()
        let matched = translations.filter { availableSources.contains($0) && seen.insert($0).inserted }
        if !matched.isEmpty { return matched }
        return NovelTranslationSource.allCases.filter { availableSources.contains($0) }
    }

    public static func load(from defaults: UserDefaults) -> WebNovelDownloadPreferences {
        guard let data = defaults.data(forKey: SettingsKey.Download.webNovelPreferences),
              let decoded = try? JSONDecoder().decode(WebNovelDownloadPreferences.self, from: data) else {
            return .default
        }
        return decoded
    }

    public func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: SettingsKey.Download.webNovelPreferences)
    }
}

/// 文库下载面板的本机记忆偏好；仅存本机，不参与 WebDAV 同步。
public struct WenkuDownloadPreferences: Equatable, Codable, Sendable {
    public var mode: WenkuEPUBMode
    public var translator: WenkuTranslator?

    public static let `default` = WenkuDownloadPreferences(mode: .translated, translator: nil)

    public init(mode: WenkuEPUBMode, translator: WenkuTranslator?) {
        self.mode = mode
        self.translator = translator
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = Self.default
        mode = try c.decodeIfPresent(WenkuEPUBMode.self, forKey: .mode) ?? fallback.mode
        translator = try c.decodeIfPresent(WenkuTranslator.self, forKey: .translator)
    }

    /// 上游暂不支持原文单独下载，若历史值异常为原文则回退为译文。
    public var resolvedMode: WenkuEPUBMode {
        mode == .original ? .translated : mode
    }

    /// 记忆译源在当前分卷可用时直接选用并标记为自定义选择，否则回退为当前分卷首个可用译源。
    public func resolvedTranslator(availableTranslators: [WenkuTranslator]) -> (translator: WenkuTranslator, isCustomSelection: Bool) {
        if let saved = translator, availableTranslators.contains(saved) {
            return (saved, true)
        }
        return (availableTranslators.first ?? .sakura, false)
    }

    public static func load(from defaults: UserDefaults) -> WenkuDownloadPreferences {
        guard let data = defaults.data(forKey: SettingsKey.Download.wenkuPreferences),
              let decoded = try? JSONDecoder().decode(WenkuDownloadPreferences.self, from: data) else {
            return .default
        }
        return decoded
    }

    public func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: SettingsKey.Download.wenkuPreferences)
    }
}

/// 快捷项按稳定标识存储。书籍能力仅影响可用性，切换阅读器时不能改写按钮位置。
enum ReaderShortcut: String, CaseIterable, Identifiable {
    var id: String { rawValue }
    case contents, bookmarks, speech, settings, autoRead, notes, question, characters, timeline, images

    static let defaults: [Self] = [.contents, .bookmarks, .speech, .settings]

    static func layout(_ raw: String) -> [Self] {
        let ids = raw.components(separatedBy: ",")
        guard (3...4).contains(ids.count), Set(ids).count == ids.count else { return defaults }
        // 搜索已固定在顶栏。旧布局中只替换搜索所在位置，保留其余快捷项及顺序。
        var items = ids.compactMap(Self.init(rawValue:))
        if let index = ids.firstIndex(of: "search"), items.count == ids.count - 1,
           let replacement = defaults.first(where: { !items.contains($0) }) {
            items.insert(replacement, at: index)
        }
        guard items.count == ids.count else { return defaults }
        return items
    }
}
