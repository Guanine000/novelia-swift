import Foundation

/// 一次重试只刷新发起时的章节。attempt 唤醒视图任务，消费标记不会再次触发加载。
struct OnlineChapterRetry {
    private(set) var attempt = 0
    private var target: String?

    mutating func request(_ chapterID: String) {
        target = chapterID
        attempt += 1
    }

    mutating func consume(for chapterID: String) -> Bool {
        defer { target = nil }
        return target == chapterID
    }
}

/// ReaderSettings拥有的磁盘缓存；actor串行化写入和清理，清理时仅使对应账号、书籍的请求失效。
actor OnlineChapterOfflineStore {
    struct Entry: Codable, Identifiable, Sendable {
        let id: String
        let account: String
        let bookID: String
        let bookTitle: String
        let chapter: NovelChapter
        let savedAt: Date
        var bytes: Int
    }
    /// 作品目录快照：保存在 `catalogs/` 子目录下，不影响旧版单章缓存文件扫描。
    struct CatalogSnapshot: Codable, Sendable {
        let account: String
        let bookID: String
        let novel: Novel
        let savedAt: Date
    }
    /// 轻量元数据索引记录：保存在 `meta/index.json`，避免打开目录或管理页时扫描并反序列化全部章节正文。
    private struct IndexRecord: Codable, Sendable {
        let id: String
        let account: String
        let bookID: String
        let bookTitle: String
        let chapterID: String
        let chapterTitle: String
        let originalTitle: String?
        let volumeTitle: String?
        let originalVolumeTitle: String?
        let updatedAt: Int64?
        let savedAt: Date
        let bytes: Int

        init(entry: Entry, fileBytes: Int) {
            id = entry.id
            account = entry.account
            bookID = entry.bookID
            bookTitle = entry.bookTitle
            chapterID = entry.chapter.id
            chapterTitle = entry.chapter.title
            originalTitle = entry.chapter.originalTitle
            volumeTitle = entry.chapter.volumeTitle
            originalVolumeTitle = entry.chapter.originalVolumeTitle
            updatedAt = entry.chapter.updatedAt
            savedAt = entry.savedAt
            bytes = entry.bytes > 0 ? entry.bytes : fileBytes
        }

        func toLightweightEntry() -> Entry {
            Entry(
                id: id,
                account: account,
                bookID: bookID,
                bookTitle: bookTitle,
                chapter: NovelChapter(
                    id: chapterID,
                    title: chapterTitle,
                    originalText: "",
                    translatedText: "",
                    originalTitle: originalTitle,
                    volumeTitle: volumeTitle,
                    originalVolumeTitle: originalVolumeTitle,
                    updatedAt: updatedAt
                ),
                savedAt: savedAt,
                bytes: bytes
            )
        }
    }
    private let directory: URL
    private var indexByID: [String: IndexRecord]?
    /// 同章等待者共享请求。最后一个等待者退出前保留记录，清理才能拦住所有迟到的写入。
    private final class Flight {
        let account: String
        let bookID: String
        let task: Task<NovelChapter, Error>
        var waiters = 0
        var invalidated = false

        init(account: String, bookID: String, task: Task<NovelChapter, Error>) {
            self.account = account
            self.bookID = bookID
            self.task = task
        }
    }
    private var flights: [String: Flight] = [:]
    init(directory: URL) { self.directory = directory }
    private func identity(book: Novel, chapter: String, account: String) -> String {
        FileContentHash.sha256(Data("\(account)|\(book.providerId ?? "")|\(book.novelId ?? book.id)|\(chapter)".utf8))
    }
    private func catalogIdentity(bookID: String, account: String) -> String {
        FileContentHash.sha256(Data("\(account)|\(bookID)".utf8))
    }
    private func path(_ id: String) -> URL { directory.appendingPathComponent(id + ".json") }
    private var catalogsDirectory: URL { directory.appendingPathComponent("catalogs", isDirectory: true) }
    private var metaDirectory: URL { directory.appendingPathComponent("meta", isDirectory: true) }
    private var indexURL: URL { metaDirectory.appendingPathComponent("index.json") }
    private func catalogPath(bookID: String, account: String) -> URL {
        catalogsDirectory.appendingPathComponent(catalogIdentity(bookID: bookID, account: account) + ".json")
    }

    /// 按需加载轻量元数据索引；旧版目录尚无索引文件或索引损坏时，一次性扫描单章缓存重建并落盘。
    private func loadIndexIfNeeded() throws -> [String: IndexRecord] {
        if let indexByID { return indexByID }
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([String: IndexRecord].self, from: data) {
            indexByID = decoded
            return decoded
        }
        var rebuilt: [String: IndexRecord] = [:]
        if FileManager.default.fileExists(atPath: directory.path) {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            let decoder = JSONDecoder()
            for url in files where url.pathExtension == "json" {
                guard let data = try? Data(contentsOf: url),
                      let entry = try? decoder.decode(Entry.self, from: data) else { continue }
                rebuilt[entry.id] = IndexRecord(entry: entry, fileBytes: data.count)
            }
        }
        indexByID = rebuilt
        if !rebuilt.isEmpty {
            try? persistIndex(rebuilt)
        }
        return rebuilt
    }

    private func persistIndex(_ index: [String: IndexRecord]) throws {
        try FileManager.default.createDirectory(at: metaDirectory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(index)
        try data.write(to: indexURL, options: .atomic)
    }

    /// 索引加载或持久化失败时主动失效内存与磁盘副本，避免用残缺数据覆写索引或留下幽灵条目。
    private func invalidateIndex() {
        indexByID = nil
        try? FileManager.default.removeItem(at: indexURL)
    }

    /// 保存网络小说目录快照，供离线状态下在作品详情页与「离线章节」管理页直接打开目录。
    func saveCatalog(_ novel: Novel, account: String) throws {
        guard !novel.chapters.isEmpty else { return }
        // 目录快照仅保存轻量章节清单，不重复写入正文，避免目录文件过大。
        let lightweightChapters = novel.chapters.map { chapter in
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
        let slimNovel = Novel(
            id: novel.id,
            title: novel.title,
            author: novel.author,
            originalTitle: novel.originalTitle,
            summary: novel.summary,
            genres: novel.genres,
            chapters: lightweightChapters,
            accent: novel.accent,
            providerId: novel.providerId,
            novelId: novel.novelId,
            wenkuId: novel.wenkuId,
            cloudFavoriteFolderID: novel.cloudFavoriteFolderID,
            translationChapterCounts: novel.translationChapterCounts,
            totalCharacters: novel.totalCharacters,
            publicationType: novel.publicationType
        )
        let snapshot = CatalogSnapshot(account: account, bookID: novel.id, novel: slimNovel, savedAt: Date())
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= 4 * 1024 * 1024 else { return }
        try FileManager.default.createDirectory(at: catalogsDirectory, withIntermediateDirectories: true)
        try data.write(to: catalogPath(bookID: novel.id, account: account), options: .atomic)
    }

    /// 读取已缓存的作品目录；若仅有旧版单章缓存而无目录快照，则自动从已缓存章节重建可读目录。
    func cachedCatalog(bookID: String, account: String) -> Novel? {
        if let data = try? Data(contentsOf: catalogPath(bookID: bookID, account: account)),
           let snapshot = try? JSONDecoder().decode(CatalogSnapshot.self, from: data),
           snapshot.account == account,
           snapshot.bookID == bookID,
           !snapshot.novel.chapters.isEmpty {
            return snapshot.novel
        }
        guard let all = try? entries(account: account) else { return nil }
        let matched = all.filter { $0.bookID == bookID }.sorted { $0.savedAt < $1.savedAt }
        guard let first = matched.first else { return nil }
        var providerId: String?
        var novelId: String?
        let parts = bookID.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        if parts.count == 3, parts[0] == "remote" {
            providerId = String(parts[1])
            novelId = String(parts[2])
        }
        let chapters = matched.map { entry in
            NovelChapter(
                id: entry.chapter.id,
                title: entry.chapter.title,
                originalText: "",
                translatedText: "",
                originalTitle: entry.chapter.originalTitle,
                volumeTitle: entry.chapter.volumeTitle,
                originalVolumeTitle: entry.chapter.originalVolumeTitle,
                updatedAt: entry.chapter.updatedAt
            )
        }
        return Novel(
            id: bookID,
            title: first.bookTitle,
            author: providerId ?? "离线缓存",
            summary: "当前展示的是本机已缓存章节目录（共 \(chapters.count) 章），联网后可刷新完整作品信息。",
            genres: [],
            chapters: chapters,
            accent: .moss,
            providerId: providerId,
            novelId: novelId
        )
    }

    /// 列出指定账号在 `catalogs/` 下实际保存的全部作品目录快照（不含无快照的散章），按保存时间倒序。
    func catalogSnapshots(account: String) -> [CatalogSnapshot] {
        guard FileManager.default.fileExists(atPath: catalogsDirectory.path),
              let files = try? FileManager.default.contentsOfDirectory(at: catalogsDirectory, includingPropertiesForKeys: nil) else {
            return []
        }
        var snapshots: [CatalogSnapshot] = []
        let decoder = JSONDecoder()
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? decoder.decode(CatalogSnapshot.self, from: data),
                  snapshot.account == account else { continue }
            snapshots.append(snapshot)
        }
        return snapshots.sorted { $0.savedAt > $1.savedAt }
    }

    func cachedChapterIDs(bookID: String, account: String) -> Set<String> {
        guard let index = try? loadIndexIfNeeded() else { return [] }
        return Set(index.values.lazy.filter { $0.account == account && $0.bookID == bookID }.map(\.chapterID))
    }
    /// 返回指定账号的离线章节轻量清单（仅含元数据与字节数，不含章节正文；读正文请调用 `cached`/`cachedChapter`/`chapter`）。
    func entries(account: String) throws -> [Entry] {
        let index = try loadIndexIfNeeded()
        return index.values
            .filter { $0.account == account }
            .map { $0.toLightweightEntry() }
            .sorted { $0.savedAt > $1.savedAt }
    }
    /// 按单章缓存条目 ID 读取正文，供无目录快照但有本机章节的场景直接打开离线正文。
    func cachedChapter(entryID: String, account: String) -> NovelChapter? {
        guard let data = try? Data(contentsOf: path(entryID)),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.account == account else { return nil }
        return entry.chapter
    }
    func cached(book: Novel, chapter: String, account: String) -> NovelChapter? {
        guard let data = try? Data(contentsOf: path(identity(book: book, chapter: chapter, account: account))),
              let entry = try? JSONDecoder().decode(Entry.self, from: data), entry.account == account else { return nil }
        return entry.chapter
    }
    func chapter(_ listed: NovelChapter, book: Novel, account: String, service: any NovelContentService, refresh: Bool = false) async throws -> NovelChapter {
        if !refresh, let value = cached(book: book, chapter: listed.id, account: account) { return value }
        guard let provider = book.providerId, let novelID = book.novelId else { return listed }
        let id = identity(book: book, chapter: listed.id, account: account)
        let flight: Flight
        if let pending = flights[id] {
            flight = pending
        } else {
            let task = Task { try await service.chapter(providerId: provider, novelId: novelID, chapterId: listed.id) }
            flight = Flight(account: account, bookID: book.id, task: task)
            flights[id] = flight
        }
        flight.waiters += 1
        defer {
            flight.waiters -= 1
            if flight.waiters == 0, flights[id] === flight { flights[id] = nil }
        }
        let chapter = try await flight.task.value
        try Task.checkCancellation()
        guard !flight.invalidated else { throw CancellationError() }
        let entry = Entry(id: id, account: account, bookID: book.id, bookTitle: book.title, chapter: chapter, savedAt: Date(), bytes: 0)
        let data = try JSONEncoder().encode(entry)
        guard data.count <= 16 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: path(id), options: .atomic)
        if var index = try? loadIndexIfNeeded() {
            index[id] = IndexRecord(entry: entry, fileBytes: data.count)
            indexByID = index
            if (try? persistIndex(index)) == nil {
                invalidateIndex()
            }
        } else {
            invalidateIndex()
        }
        if !book.chapters.isEmpty,
           !FileManager.default.fileExists(atPath: catalogPath(bookID: book.id, account: account).path) {
            try? saveCatalog(book, account: account)
        }
        return chapter
    }
    func remove(account: String, bookID: String? = nil) throws {
        for (id, flight) in flights where flight.account == account && (bookID == nil || flight.bookID == bookID) {
            flight.invalidated = true
            flight.task.cancel()
            flights.removeValue(forKey: id)
        }
        var index = try loadIndexIfNeeded()
        let idsToRemove = index.values
            .filter { $0.account == account && (bookID == nil || $0.bookID == bookID) }
            .map(\.id)
        for id in idsToRemove {
            let fileURL = path(id)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.removeItem(at: fileURL)
            }
            index.removeValue(forKey: id)
        }
        indexByID = index
        if !idsToRemove.isEmpty, (try? persistIndex(index)) == nil {
            invalidateIndex()
        }
        if let bookID {
            let catalog = catalogPath(bookID: bookID, account: account)
            if FileManager.default.fileExists(atPath: catalog.path) {
                try? FileManager.default.removeItem(at: catalog)
            }
        } else if FileManager.default.fileExists(atPath: catalogsDirectory.path),
                  let files = try? FileManager.default.contentsOfDirectory(at: catalogsDirectory, includingPropertiesForKeys: nil) {
            for url in files where url.pathExtension == "json" {
                if let data = try? Data(contentsOf: url),
                   let snapshot = try? JSONDecoder().decode(CatalogSnapshot.self, from: data),
                   snapshot.account == account {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }
}
