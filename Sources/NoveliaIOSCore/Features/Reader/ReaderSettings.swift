import Combine
import Foundation

/// LocalAppServices 持有并注入各阅读器的共用偏好，使用同一进度接口与偏好存储。
/// 保持设备上已有的存储键、默认开关和已保存的引擎选择不变。
/// EPUB 专属排版选项仍保存在原有样式对象中。
@MainActor
final class ReaderSettings: ObservableObject {
    @Published private(set) var activeBookID: String?
    @Published private(set) var bookPreferences: [String: BookReadingPreferences] = [:]
    @Published var projectionRevision = 0
    @Published var txtAdjustmentRevision = 0
    private(set) var txtAdjustmentRecords: [String: SyncedTXTChapterAdjustment] = [:]
    /// 只属于当前安装的阅读会话代次，防止旧阅读器退出时写回旧目录位置。
    private(set) var txtReaderIdentities: [String: String] = [:]
    func registerTXTBook(_ book: TXTParsedBook) { txtReaderIdentities[book.contentHash] = book.rulesFingerprint }
    func invalidateTXTBook(hash: String) { txtReaderIdentities.removeValue(forKey: hash) }
    let characters: CharacterLexiconStore
    let recaps: ReadingRecapStore
    let worldview: WorldviewLexiconStore
    let remainingTime: ReadingTimeEstimateStore
    let txtAdjustments: TXTChapterAdjustmentStore
    let offlineChapters: OnlineChapterOfflineStore
    let offlineChapterBatch = OfflineChapterBatch()
    private static let bookPreferencesKey = "reader.bookPreferences.v1"
    var usesBookPreferences: Bool { activeStylePreferences != nil }
    private var activeStylePreferences: BookReadingPreferences? {
        guard let value = activePreferences, value.styleOverride ?? true else { return nil }
        return value
    }
    var activePreferences: BookReadingPreferences? { activeBookID.flatMap { bookPreferences[$0] } }
    var projection: ReadingTextProjection { activePreferences?.projection ?? .init() }
    var styleStorageKey: String { usesBookPreferences ? "reader.bookStyle.v1." + FileContentHash.sha256(Data((activeBookID ?? "").utf8)) : Self.epubStyleKey }
    func activateBook(_ id: String) { if activeBookID != id { activeBookID = id } }
    func deactivateBook(_ id: String) { if activeBookID == id { activeBookID = nil } }
    func setBookPreferencesEnabled(_ enabled: Bool) {
        guard let id = activeBookID else { return }
        if enabled, !usesBookPreferences {
            let textProjection = projection
            bookPreferences[id] = .init(fontSize: fontSize, appearance: appearanceRaw, paged: pagedTextReading,
                                        layout: defaults.data(forKey: Self.epubStyleKey), styleOverride: true, projection: textProjection)
            if let data = bookPreferences[id]?.layout { defaults.set(data, forKey: styleStorageKey) }
        } else if !enabled {
            bookPreferences[id]?.styleOverride = false
            defaults.removeObject(forKey: "reader.bookStyle.v1." + FileContentHash.sha256(Data(id.utf8)))
        }
        saveBookPreferences(); projectionRevision += 1
    }
    func setProjection(_ value: ReadingTextProjection) {
        guard let id = activeBookID else { return }
        if bookPreferences[id] == nil {
            bookPreferences[id] = .init(fontSize: storedFontSize, appearance: storedAppearance, paged: storedPagedText,
                                        layout: nil, styleOverride: false)
        }
        bookPreferences[id]?.projection = value.normalized
        bookPreferences[id]?.projectionUpdatedAt = Date()
        saveBookPreferences(); projectionRevision += 1
    }

    /// 本机需要同步的单书文字处理；只包含用户明确设置过且通过校验的记录。
    var textProjectionRecords: [String: ReaderTextProjectionRecord] {
        Dictionary(uniqueKeysWithValues: bookPreferences.compactMap { id, preferences in
            guard let updatedAt = preferences.projectionUpdatedAt,
                  updatedAt.timeIntervalSince1970.isFinite,
                  ReaderTextProjectionRecord.isValidKey(id) else { return nil }
            let record = ReaderTextProjectionRecord(projection: preferences.projection, updatedAt: updatedAt)
            guard record.isValid else { return nil }
            return (id, record)
        })
    }

    /// 合并远端单书文字处理；较新的记录胜出，当前打开的书会重新排版。
    func applyTextProjectionRecords(_ records: [String: ReaderTextProjectionRecord]) {
        var changed = false
        for (id, record) in records where ReaderTextProjectionRecord.isValidKey(id) && record.isValid {
            let localAt = bookPreferences[id]?.projectionUpdatedAt
            guard record.updatedAt > (localAt ?? .distantPast) else { continue }
            if bookPreferences[id] == nil {
                bookPreferences[id] = .init(fontSize: storedFontSize, appearance: storedAppearance,
                                            paged: storedPagedText, layout: nil, styleOverride: false)
            }
            bookPreferences[id]?.projection = record.projection.normalized
            bookPreferences[id]?.projectionUpdatedAt = record.updatedAt
            changed = true
        }
        if changed { saveBookPreferences(); projectionRevision += 1 }
    }

    /// 本地保存 TXT 手工分章后刷新内存缓存并通知自动同步。
    func recordTXTAdjustment(_ record: SyncedTXTChapterAdjustment) {
        guard record.isValid else { return }
        txtAdjustmentRecords[record.contentHash] = record
        txtAdjustmentRevision += 1
    }

    /// 合并远端同步来的 TXT 手工分章并写盘；发生变更时使旧目录缓存失效并推进修订号。
    func applySyncedTXTAdjustments(_ records: [String: SyncedTXTChapterAdjustment]) async throws {
        let changed = try await txtAdjustments.applySynced(records)
        guard !changed.isEmpty else { return }
        txtAdjustmentRecords = await txtAdjustments.allSyncRecords()
        for hash in changed { invalidateTXTBook(hash: hash) }
        txtAdjustmentRevision += 1
    }
    private func saveBookPreferences() {
        if let data = try? JSONEncoder().encode(bookPreferences) { defaults.set(data, forKey: Self.bookPreferencesKey) }
    }
    static let fontRange: ClosedRange<Double> = 12...36
    static let epubStyleKey = "epubPrototype.readerStyle.v1"
    let positions: any ReadingPositionProviding
    /// EPUB 与本地 TXT 的书签；未注入时只保存在内存。
    let bookmarks: ReaderBookmarkStore
    /// 阅读器摘录、高亮与笔记；由 App 组装注入同一实例。
    let annotations: ReaderAnnotationStore
    let webEPUBMaps: WebNovelEPUBMapStore
    let defaults: UserDefaults
    /// 原生分页独有的本机动画偏好；不改变排版样式或 Readium 的导航方式。
    @Published var nativePageCurlEnabled: Bool {
        didSet { defaults.set(nativePageCurlEnabled, forKey: SettingsKey.readerNativePageCurl) }
    }
    /// Readium 独立的本机翻页偏好，不继承或改写原生引擎的选择。
    @Published var readiumPageCurlEnabled: Bool {
        didSet { defaults.set(readiumPageCurlEnabled, forKey: SettingsKey.readerReadiumPageCurl) }
    }
    @Published private var storedFontSize: Double
    @Published private var storedAppearance: String
    @Published private var storedPagedText: Bool

    init(defaults: UserDefaults = .standard, positions: (any ReadingPositionProviding)? = nil,
         bookmarks: ReaderBookmarkStore? = nil, annotations: ReaderAnnotationStore? = nil,
         offlineDirectory: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        offlineChapters = OnlineChapterOfflineStore(directory: offlineDirectory ?? (defaults === UserDefaults.standard ? support.appendingPathComponent("OfflineChapters") : FileManager.default.temporaryDirectory.appendingPathComponent("OfflineChapters-" + UUID().uuidString)))
        let adjustmentsDir = defaults === UserDefaults.standard
            ? support.appendingPathComponent("TXTChapterAdjustments", isDirectory: true)
            : (offlineDirectory ?? FileManager.default.temporaryDirectory.appendingPathComponent("TXTAdjustments-" + UUID().uuidString)).appendingPathComponent("TXTChapterAdjustments", isDirectory: true)
        txtAdjustments = TXTChapterAdjustmentStore(directory: adjustmentsDir)
        txtAdjustmentRecords = TXTChapterAdjustmentStore.loadAllSyncRecords(in: adjustmentsDir)
        characters = CharacterLexiconStore(defaults: defaults, portraitDirectory: defaults === UserDefaults.standard
            ? support.appendingPathComponent("CharacterPortraits", isDirectory: true)
            : (offlineDirectory ?? FileManager.default.temporaryDirectory.appendingPathComponent("Characters-" + UUID().uuidString)).appendingPathComponent("CharacterPortraits", isDirectory: true))
        recaps = ReadingRecapStore(defaults: defaults)
        worldview = WorldviewLexiconStore(defaults: defaults)
        remainingTime = ReadingTimeEstimateStore(defaults: defaults)
        self.positions = positions ?? ReadingPositionStore(defaults: defaults)
        self.bookmarks = bookmarks ?? ReaderBookmarkStore()
        self.annotations = annotations ?? ReaderAnnotationStore()
        self.defaults = defaults
        nativePageCurlEnabled = defaults.bool(forKey: SettingsKey.readerNativePageCurl)
        readiumPageCurlEnabled = defaults.bool(forKey: SettingsKey.readerReadiumPageCurl)
        bookPreferences = defaults.data(forKey: Self.bookPreferencesKey).flatMap { try? JSONDecoder().decode([String: BookReadingPreferences].self, from: $0) } ?? [:]
        self.webEPUBMaps = WebNovelEPUBMapStore(defaults: defaults)
        let epubStyle = defaults.data(forKey: Self.epubStyleKey)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let previousFont = defaults.object(forKey: SettingsKey.readerFontSize) as? Double
            ?? (epubStyle?["fontSize"] as? Double) ?? 20
        storedFontSize = Self.normalizedFontSize(previousFont)
        storedAppearance = Self.normalizedAppearance(defaults.string(forKey: SettingsKey.readerAppearance) ?? "system")
        storedPagedText = defaults.bool(forKey: SettingsKey.readerPagedText)
    }

    var fontSize: Double {
        get { activeStylePreferences.map { Self.normalizedFontSize($0.fontSize) } ?? storedFontSize }
        set {
            let value = Self.normalizedFontSize(newValue)
            if usesBookPreferences, let id = activeBookID { bookPreferences[id]?.fontSize = value; saveBookPreferences(); return }
            if storedFontSize != value { storedFontSize = value }
            defaults.set(value, forKey: SettingsKey.readerFontSize)
            // 保持旧版应用能够读取 EPUB 样式，并保留未知字段。
            if let data = defaults.data(forKey: Self.epubStyleKey),
               var style = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                style["fontSize"] = value
                if let encoded = try? JSONSerialization.data(withJSONObject: style) {
                    defaults.set(encoded, forKey: Self.epubStyleKey)
                }
            }
        }
    }

    var appearanceRaw: String {
        get { activeStylePreferences.map { Self.normalizedAppearance($0.appearance) } ?? storedAppearance }
        set {
            let value = Self.normalizedAppearance(newValue)
            if usesBookPreferences, let id = activeBookID { bookPreferences[id]?.appearance = value; saveBookPreferences(); return }
            if storedAppearance != value { storedAppearance = value }
            defaults.set(value, forKey: SettingsKey.readerAppearance)
        }
    }

    /// 在线小说与 TXT 使用分页阅读器；默认仍为滚动模式。
    var pagedTextReading: Bool {
        get { activeStylePreferences?.paged ?? storedPagedText }
        set {
            if usesBookPreferences, let id = activeBookID { bookPreferences[id]?.paged = newValue; saveBookPreferences(); return }
            if storedPagedText != newValue { storedPagedText = newValue }
            defaults.set(newValue, forKey: SettingsKey.readerPagedText)
        }
    }

    func isDark(systemIsDark: Bool) -> Bool {
        switch appearanceRaw {
        case "dark": true
        case "light": false
        default: systemIsDark
        }
    }

    func adjustFontSize(by change: Double) { fontSize += change }

    var progress: ReadingProgressStore { ReadingProgressStore(defaults: defaults) }

    /// 共用访问入口，同时分别处理章节序号与 EPUB 偏移量。
    func recordWebPosition(id: String, chapterIndex: Int) {
        positions.recordWeb(id: id, chapterIndex: chapterIndex)
    }

    /// 打开在线小说时所在章节只是恢复：与已保存的章节相同，或从未保存且从第一章开始。
    /// 恢复不写入，避免在同步前打开书时用当前时间盖过其他设备较新的进度；明确选择其他章节才记录。
    func isRestoringWebPosition(id: String, chapterIndex: Int) -> Bool {
        if let saved = positions.all()["web:\(id)"]?.chapterIndex { return saved == chapterIndex }
        return chapterIndex == 0
    }

    /// `chapterOffset` 仅由 YueduCoreText 使用；`chapterProgression` 由两个引擎写入。
    func recordEPUBPosition(hash: String, fraction: Double, spineIndex: Int, chapterOffset: Int?, chapterProgression: Double?) {
        positions.recordEPUB(hash: hash, fraction: fraction, spineIndex: spineIndex,
                                       chapterOffset: chapterOffset, chapterProgression: chapterProgression)
    }

    func epubPosition(hash: String) -> SyncedReadingPosition? {
        positions.epubPosition(hash: hash)
    }

    private static func normalizedFontSize(_ value: Double) -> Double {
        value.isFinite ? min(fontRange.upperBound, max(fontRange.lowerBound, value)) : 20
    }

    private static func normalizedAppearance(_ value: String) -> String {
        ["light", "dark", "system"].contains(value) ? value : "system"
    }
}

/// Readium：书籍给页面指定了不透明底色时，阅读器四周（边距、安全区）何时跟随它。
/// 忽略近白时也透明化正文页面、段落及行内底色；彩色底、边框及图片保持书内样式。
enum ReaderBookBackgroundFollow: String, CaseIterable, Identifiable {
    /// 忽略纯白或接近白色的书籍底色（默认）：白底书保留阅读背景，彩色页面仍铺满。
    case ignoreNearWhite
    /// 当前深浅色与横竖屏设有阅读背景图片时不跟随，保留图片。
    case keepBackgroundImage

    static let `default` = ignoreNearWhite
    /// 三个分量都不低于该值（0–1，约 #F0F0F0）视为接近白色，米白纸色也包括在内。
    static let nearWhiteThreshold = 240.0 / 255

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ignoreNearWhite: "忽略白色底色"
        case .keepBackgroundImage: "保留背景图片"
        }
    }

    /// 已保存值无法识别或缺失时使用默认规则。
    init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .default
    }

    func follows(red: Double, green: Double, blue: Double, hasBackgroundImage: Bool) -> Bool {
        switch self {
        case .ignoreNearWhite: min(red, green, blue) < Self.nearWhiteThreshold
        case .keepBackgroundImage: !hasBackgroundImage
        }
    }
}


/// ReaderSettings 持有当前进程的单书缓存批次，页面重建时继续观察同一个任务。
@MainActor
final class OfflineChapterBatch: ObservableObject {
    struct Progress {
        let account: String
        let bookID: String
        let title: String
        let total: Int
        var completed = 0
        var failed = 0
        var lastError: String?
        var isRunning = true
        var wasCancelled = false

        var summary: String {
            let status = wasCancelled ? "已取消。已处理" : "已处理"
            return "\(status)\(completed)/\(total)章，失败\(failed)章。" + (lastError.map { " \($0)" } ?? "")
        }
    }

    @Published private(set) var progress: Progress?
    private var job: Task<Void, Never>?

    var isRunning: Bool { job != nil }

    func start(book: Novel, range: ClosedRange<Int>, account: String, cache: OnlineChapterOfflineStore,
               service: any NovelContentService,
               queue: DownloadQueue? = nil,
               isCurrentAccount: @escaping @MainActor () -> Bool) {
        guard range.lowerBound >= 0, range.upperBound < book.chapters.count,
              range.count <= 200, isCurrentAccount() else { return }

        if let queue {
            let subtitle = "第 \(range.lowerBound + 1)–\(range.upperBound + 1) 章（共 \(range.count) 章）"
            _ = queue.enqueue(
                id: "offline:\(account):\(book.id)",
                kind: .offlineChapters,
                lane: .offlineChapters,
                title: book.title,
                subtitle: subtitle,
                accountScope: account,
                work: { [weak self] report in
                    guard let self else { return }
                    try await self.runBatch(
                        book: book,
                        range: range,
                        account: account,
                        cache: cache,
                        service: service,
                        isCurrentAccount: isCurrentAccount,
                        report: report
                    )
                }
            )
            return
        }

        guard job == nil else { return }
        job = Task { [weak self] in
            guard let self else { return }
            defer { self.job = nil }
            _ = try? await self.runBatch(
                book: book,
                range: range,
                account: account,
                cache: cache,
                service: service,
                isCurrentAccount: isCurrentAccount,
                report: nil
            )
        }
    }

    private func runBatch(
        book: Novel,
        range: ClosedRange<Int>,
        account: String,
        cache: OnlineChapterOfflineStore,
        service: any NovelContentService,
        isCurrentAccount: @escaping @MainActor () -> Bool,
        report: DownloadQueue.ProgressReporter?
    ) async throws {
        var state = Progress(account: account, bookID: book.id, title: book.title, total: range.count)
        progress = state
        report?(0, "已处理 0 / \(range.count) 章")
        defer {
            state.wasCancelled = state.completed < state.total
            state.isRunning = false
            progress = progress != nil && isCurrentAccount() ? state : nil
        }

        for index in range {
            guard !Task.isCancelled, isCurrentAccount() else {
                throw CancellationError()
            }
            do {
                _ = try await cache.chapter(book.chapters[index], book: book, account: account, service: service)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard !Task.isCancelled, isCurrentAccount() else {
                    throw CancellationError()
                }
                state.failed += 1
                state.lastError = error.localizedDescription
            }
            guard progress != nil, isCurrentAccount() else {
                throw CancellationError()
            }
            state.completed += 1
            progress = state
            let fraction = Double(state.completed) / Double(max(1, state.total))
            let detail = state.failed > 0
                ? "已处理 \(state.completed) / \(state.total) 章（失败 \(state.failed) 章）"
                : "已处理 \(state.completed) / \(state.total) 章"
            report?(fraction, detail)
        }

        if state.failed > 0 {
            throw NSError(
                domain: "OfflineChapterBatch",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: state.summary]
            )
        }
    }

    func cancel() {
        job?.cancel()
    }

    func accountDidChange(to account: String) {
        guard let progress, progress.account != account else { return }
        cancel()
        self.progress = nil
    }

    func dismissResult() {
        guard !isRunning else { return }
        progress = nil
    }
}
