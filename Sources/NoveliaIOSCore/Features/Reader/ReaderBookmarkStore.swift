import Combine
import Foundation

/// LocalAppServices 持有、经 `ReaderSettings.bookmarks` 交给各阅读器的书签存储；同步通过 App 适配访问同一实例。
/// 保存在 Application Support/Bookmarks/bookmarks.json，键为书签 ID。书签很少变化，修改时直接原子写入。
/// `directory` 为 nil 时只在内存中保存（测试与未注入的组装使用）。
@MainActor
final class ReaderBookmarkStore: ObservableObject {
    @Published private(set) var records: [String: ReaderBookmark] = [:]
    private let fileURL: URL?

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bookmarks", isDirectory: true)
    }

    init(directory: URL? = nil) {
        fileURL = directory?.appendingPathComponent("bookmarks.json")
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: ReaderBookmark].self, from: data) {
            records = saved.filter { $0.key == $0.value.id.uuidString && $0.value.isValid }
        }
    }

    /// 一本书未删除的书签，按章节与章内位置排序。
    func bookmarks(for bookKey: String) -> [ReaderBookmark] {
        records.values.filter { $0.bookKey == bookKey && !$0.isDeleted }.sorted {
            ($0.chapterIndex, $0.chapterProgression, $0.createdAt) < ($1.chapterIndex, $1.chapterProgression, $1.createdAt)
        }
    }

    /// 当前页范围内（同一章，章内比例在 `range` 中）的书签。
    func bookmarks(for bookKey: String, chapter: Int, in range: Range<Double>) -> [ReaderBookmark] {
        bookmarks(for: bookKey).filter {
            $0.chapterIndex == chapter && (range.contains($0.chapterProgression) || $0.chapterProgression == range.lowerBound)
        }
    }

    /// 返回当前页范围内命中的全部未删除书签；提供稳定 `chapterID` 时优先按 `chapterID` 匹配，否则按章序号匹配。
    /// 仅对下界保留微小浮点容差，吸收翻回同一页时 `locator.locations.progression` 的细微抖动，避免误吞上一页书签。
    func matchingBookmarks(for bookKey: String, chapter: Int, chapterID: String? = nil, in range: Range<Double>) -> [ReaderBookmark] {
        let lowerTolerance = min(max(0, range.upperBound - range.lowerBound) * 0.005, 5e-5)
        let minProgression = max(0, range.lowerBound - lowerTolerance)
        return bookmarks(for: bookKey).filter { mark in
            (chapterID.map { mark.chapterID == $0 } ?? (mark.chapterIndex == chapter))
                && mark.chapterProgression >= minProgression
                && (mark.chapterProgression < range.upperBound || mark.chapterProgression == range.lowerBound)
        }
    }

    /// 当前页范围内是否已有书签；提供稳定 `chapterID` 时优先按 `chapterID` 匹配，否则按章序号匹配。
    func hasBookmark(for bookKey: String, chapter: Int, chapterID: String? = nil, in range: Range<Double>) -> Bool {
        !matchingBookmarks(for: bookKey, chapter: chapter, chapterID: chapterID, in: range).isEmpty
    }

    @discardableResult
    func add(bookKey: String, chapterIndex: Int, progression: Double, chapterTitle: String?, snippet: String,
             now: Date = Date(), chapterID: String? = nil) throws -> ReaderBookmark {
        let cleaned = snippet.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bookmark = ReaderBookmark(
            id: UUID(), bookKey: bookKey, chapterIndex: max(0, chapterIndex),
            chapterProgression: progression.isFinite ? min(1, max(0, progression)) : 0,
            chapterTitle: chapterTitle.map { String($0.prefix(200)) },
            snippet: String(cleaned.prefix(ReaderBookmark.maxSnippetLength)), createdAt: now, updatedAt: now, chapterID: chapterID)
        var next = records
        next[bookmark.id.uuidString] = bookmark
        try save(next)
        return bookmark
    }

    /// 删除保留为墓碑，使其他设备同步后也删除。
    func remove(_ id: UUID, now: Date = Date()) throws {
        try remove([id], now: now)
    }

    /// 同一页有多个书签时一次提交，失败不产生部分删除。
    func remove(_ ids: [UUID], now: Date = Date()) throws {
        var next = records
        for id in ids {
            guard var bookmark = next[id.uuidString], !bookmark.isDeleted else { continue }
            bookmark.deleted = true
            bookmark.updatedAt = now
            next[id.uuidString] = bookmark
        }
        try save(next)
    }

    /// WebDAV 合并后的书签。
    func applySynced(_ remote: [String: ReaderBookmark]) throws {
        try save(ReaderBookmark.merged(records, remote))
    }

    /// 映射更正允许修正同一历史时间的章节ID，不提升时间；较新的状态和删除墓碑仍受保护。
    func applyMigration(_ copies: [String: ReaderBookmark]) throws {
        var next = ReaderBookmark.merged(records, copies)
        for (id, copy) in copies where copy.isValid {
            if let saved = records[id], saved.updatedAt == copy.updatedAt,
               !saved.isDeleted, saved.chapterID != copy.chapterID { next[id] = copy }
        }
        try save(next)
    }

    private func save(_ next: [String: ReaderBookmark]) throws {
        guard next != records else { return }
        // 持久化成功才发布；失败保留旧状态，由阅读界面或同步调用方呈现错误并允许重试。
        if let fileURL {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: fileURL, options: .atomic)
        }
        records = next
    }
}
