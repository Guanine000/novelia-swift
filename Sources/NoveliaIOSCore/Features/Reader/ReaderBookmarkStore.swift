import Combine
import Foundation

/// LocalAppServices 持有、经 `ReaderSettings.bookmarks` 交给各阅读器的书签存储；同步通过 App 适配访问同一实例。
/// 保存在 Application Support/Bookmarks/bookmarks.json，键为书签 ID。书签很少变化，修改时直接原子写入。
/// `directory` 为 nil 时只在内存中保存（测试与未注入的组装使用）。
@MainActor
final class ReaderBookmarkStore: ObservableObject {
    @Published private(set) var records: [String: ReaderBookmark] = [:]
    private let fileURL: URL?

    private struct InvalidOnlineBookmark: LocalizedError {
        var errorDescription: String? { "当前章节信息无效，无法保存段落书签。" }
    }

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
        // 在线章节没有可靠身份时拒绝写入，避免重开时校验丢弃或误跳同序号章节。
        if bookKey.hasPrefix("online:") {
            guard bookmark.isValid else { throw InvalidOnlineBookmark() }
            if let existing = bookmarks(for: bookKey).first(where: {
                $0.chapterID == chapterID && $0.chapterProgression == bookmark.chapterProgression && $0.snippet == bookmark.snippet
            }) { return existing }
        }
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

/// Readium 分页滚动视图的页首比例换算。Readium 的导航器只在滚动动画结束并经去抖后回报 `locator`（实测约 0.9 秒），
/// 书签丝带与下拉增删不能等这份滞后位置；这里直接由可见章节 WebView 的实时滚动偏移得出当前显示的页。
enum ReadiumLivePage {
    /// 把滚动偏移换算为当前页首比例（0–1）。
    /// - 分页模式（`scroll` 为 false）：偏移按视口宽度取整到最近一页，翻页动画尚未停稳时也落在页首，
    ///   不会把页中进度写入书签；结果与 Readium `utils.js` 的 `scrollX / scrollWidth` 同口径。
    /// - 滚动模式：直接使用原始偏移除以内容总长，与 `utils.js` 的 `scrollY / scrollHeight` 一致。
    /// - 偏移或尺寸无效时返回 nil，由调用方退回按 `locator` 计算；内容不足一屏时恒为 0。
    static func progression(offset: Double, viewport: Double, total: Double, scroll: Bool) -> Double? {
        guard offset.isFinite, viewport > 1, total.isFinite, total > 1 else { return nil }
        // 单屏内容没有可翻的页，任何偏移都视为页首。
        guard total >= viewport - 1 else { return 0 }
        let snapped = scroll ? offset : (offset / viewport).rounded() * viewport
        let value = min(1, max(0, snapped / total))
        return value.isFinite ? value : nil
    }
}
