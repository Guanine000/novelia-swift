// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 每个账号独立保存。成员以站点作品 ID 关联，删除分组不涉及网站收藏或文件。
struct ShelfPersonalization: Codable, Equatable {
    struct Group: Identifiable, Codable, Equatable {
        var id = UUID()
        var name: String
        var members = Set<String>()
    }

    enum Cover: Codable, Equatable {
        case photo(UUID)
        case palette(Int)
    }

    enum Sort: String, CaseIterable, Codable {
        case standard = "默认顺序", recent = "最近阅读", title = "书名", author = "作者"
    }

    struct Filter: Codable, Equatable {
        enum Reading: String, CaseIterable, Codable {
            case all = "全部", read = "有阅读记录", unread = "无阅读记录"
        }
        enum Cache: String, CaseIterable, Codable {
            case all = "全部", body = "已缓存正文", catalog = "仅目录", none = "未缓存"
        }
        var provider = ""
        var publication = ""
        var reading = Reading.all
        var cache = Cache.all
        var group: UUID?
        var ungrouped = false
        var pinnedOnly = false
    }

    var groups: [Group] = []
    var pinned = Set<String>()
    var covers: [String: Cover] = [:]
    var sort = Sort.standard
    var filter = Filter()

    mutating func removeGroup(_ id: UUID) {
        groups.removeAll { $0.id == id }
        if filter.group == id { filter.group = nil }
    }

    func validName(_ text: String, except id: UUID? = nil) -> String? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !groups.contains(where: {
            $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }) else { return nil }
        return name
    }

    static func publication(_ novel: Novel, catalog: Novel?) -> String {
        let raw = (novel.publicationType ?? catalog?.publicationType ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch raw.lowercased() {
        case "ongoing", "连载", "連載", "連載中", "连载中": return "连载中"
        case "completed", "finished", "完结", "完結", "已完结", "完結済": return "已完结"
        case "short", "shortstory", "短篇", "短編": return "短篇"
        default: return raw.isEmpty ? "未知" : raw
        }
    }

    /// 先按原分区计算默认顺序，再稳定置顶。只查询已加载资料，不为筛选逐本发请求。
    func results<Item>(_ items: [Item], novel: (Item) -> Novel, query: String,
                       history: [String: WebNovelHistoryEntry], cache: [String: WebNovelCachedBookItem]) -> [Item] {
        let members = groups.first { $0.id == filter.group }?.members
        func catalog(_ book: Novel) -> Novel? { cache[book.id]?.catalogSnapshot ?? history[book.id]?.novel }
        let matches = items.filter { item in
            let book = novel(item)
            let id = book.id
            if filter.pinnedOnly && !pinned.contains(id) { return false }
            if let members, !members.contains(id) { return false }
            if filter.ungrouped && groups.contains(where: { $0.members.contains(id) }) { return false }
            if !filter.provider.isEmpty && filter.provider != book.providerId { return false }
            if !filter.publication.isEmpty && Self.publication(book, catalog: catalog(book)) != filter.publication { return false }
            if filter.reading != .all && (history[id] != nil) != (filter.reading == .read) { return false }
            switch filter.cache {
            case .body: if (cache[id]?.cachedChapterCount ?? 0) == 0 { return false }
            case .catalog: if cache[id]?.isCatalogOnly != true { return false }
            case .none: if cache[id] != nil { return false }
            case .all: break
            }
            guard !query.isEmpty else { return true }
            return [book, catalog(book)].compactMap { $0 }.contains { value in
                [value.title, value.originalTitle ?? "", value.author].contains { $0.localizedCaseInsensitiveContains(query) }
            }
        }
        if pinned.isEmpty && sort == .standard { return matches }
        return matches.sorted { lhs, rhs in
            let a = novel(lhs), b = novel(rhs)
            if pinned.contains(a.id) != pinned.contains(b.id) { return pinned.contains(a.id) }
            switch sort {
            case .standard: return false
            case .recent: return (history[a.id]?.lastReadAt ?? .distantPast) > (history[b.id]?.lastReadAt ?? .distantPast)
            case .title: return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case .author: return (catalog(a)?.author ?? a.author).localizedStandardCompare(catalog(b)?.author ?? b.author) == .orderedAscending
            }
        }
    }
}

/// 图片先写入独立新文件，索引原子提交后才清理旧图，失败时保留原有选择。
struct ShelfFiles {
    let directory: URL

    init(root: URL, scope: String) {
        // 固定长度、全小写目录，避免账号中的路径字符及大小写不敏感文件系统上的碰撞。
        let key = FileContentHash.sha256(Data(scope.utf8))
        directory = root.appendingPathComponent(key, isDirectory: true)
    }

    private var index: URL { directory.appendingPathComponent("shelf.json") }
    func photo(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".jpg") }

    func load() throws -> ShelfPersonalization {
        guard FileManager.default.fileExists(atPath: index.path) else { return ShelfPersonalization() }
        return try JSONDecoder().decode(ShelfPersonalization.self, from: Data(contentsOf: index))
    }

    func save(_ value: ShelfPersonalization, image: (UUID, Data)? = nil) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let (id, data) = image { try data.write(to: photo(id), options: .atomic) }
        do {
            try JSONEncoder().encode(value).write(to: index, options: .atomic)
        } catch {
            if let (id, _) = image { try? FileManager.default.removeItem(at: photo(id)) }
            throw error
        }
    }
}
