// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 单书文字标注：高亮/摘录与可选笔记。
///
/// 位置以章内 UTF-16 范围和文本引文为主，页码、视图矩形和分页偏移都不持久化；
/// 原生分页、Readium 与滚动模式各自把范围和引文映射到自己的渲染坐标。
/// `quote`/`prefix`/`suffix` 对应 W3C TextQuoteSelector 的思路，重新排版或换引擎后
/// 先按引文定位；`startUTF16`/`endUTF16` 只是同一次排版下的快速缓存。
struct ReaderAnnotation: Codable, Equatable, Identifiable, Sendable {
    enum Color: String, Codable, CaseIterable, Sendable {
        case yellow, green, blue, pink, purple

        var title: String {
            switch self {
            case .yellow: "黄色"
            case .green: "绿色"
            case .blue: "蓝色"
            case .pink: "粉色"
            case .purple: "紫色"
            }
        }
    }

    enum MarkStyle: String, Codable, CaseIterable, Sendable {
        case highlight, underline, wavy, noteOnly

        var title: String {
            switch self {
            case .highlight: "高亮"
            case .underline: "下划线"
            case .wavy: "波浪线"
            case .noteOnly: "无高亮"
            }
        }
    }

    static let maxQuoteLength = 500
    static let maxContextLength = 200
    static let maxNoteLength = 4_000
    static let maxBookKeyLength = 200
    static let validKeyPrefixes = ["epub:", "txt:", "webepub:", "online:"]

    let id: UUID
    let bookKey: String
    var chapterIndex: Int
    /// 网络小说的稳定章节 ID；本地 EPUB/TXT 为 nil。
    var chapterID: String?
    /// EPUB 资源路径；TXT 与在线小说为 nil。
    var resourceHref: String?
    /// 章内比例，仅作为引文歧义时的定位提示。
    var progression: Double?
    var startUTF16: Int
    var endUTF16: Int
    var quote: String
    var prefix: String
    var suffix: String
    var projectionIdentity: String
    var color: Color
    var note: String
    let createdAt: Date
    var updatedAt: Date
    var deleted: Bool?
    /// 只有删除和显式恢复才推进代次。离线正文编辑即使设备时间超前，也不能复活旧版本。
    var recoveryGeneration: UInt64? = nil
    var generation: UInt64 { recoveryGeneration ?? 0 }

    mutating func transition(deleting: Bool, after previous: Self, at now: Date) throws {
        guard previous.generation < UInt64.max - 1 else { throw ReaderAnnotationError.changed }
        recoveryGeneration = previous.generation + 1
        deleted = deleting ? true : nil
        updatedAt = max(now, previous.updatedAt.addingTimeInterval(0.001))
    }
    /// 旧索引、草稿和 WebDAV 记录没有样式字段，继续按原有底色高亮展示。
    var markStyle: MarkStyle? = nil
    // 保留原有五色枚举作为旧客户端的回退值，精确 RGB 独立随标注同步。
    var customColorHex: String? = nil
    /// 收藏归这条摘录所有，与本机的收藏色板互不影响。旧记录缺省为未收藏。
    var favorite: Bool? = nil
    /// 标签独立合并，不能让一次整理操作覆盖另一台设备的正文编辑，或复活已删除的笔记。
    struct TagChange: Codable, Equatable, Sendable {
        let date: Date
        let removed: Bool

        func merged(with other: Self) -> Self {
            if date == other.date { return removed ? self : other }
            return date > other.date ? self : other
        }
    }
    // 缺省表示旧记录未携带标签信息。移除时保留时间，防止旧清单把标签加回来。
    var tagChanges: [String: TagChange]? = nil
    // 整理时间参与列表排序，但不参与正文版本裁决。
    var organizedAt: Date {
        max(updatedAt, tagChanges?.values.map(\.date).max() ?? updatedAt)
    }
    var tags: [String] {
        (tagChanges ?? [:]).compactMap { $0.value.removed ? nil : $0.key }.sorted()
    }
    static func tagName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#＃")).trimmingCharacters(in: .whitespaces)
            .precomposedStringWithCanonicalMapping
        guard !name.isEmpty, name.count <= 24, name.utf8.count <= 128,
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return name
    }
    // 旧记录没有范围字段，仍按正文选区处理。自由笔记不使用虚构引文或页内定位。
    enum NoteScope: String, Codable, Sendable {
        case book, chapter
        var title: String { self == .book ? "整书笔记" : "章节笔记" }
    }
    var noteScope: NoteScope? = nil
    var sectionTitle: String? = nil
    var isFavorite: Bool { favorite == true }
    var inkKey: String { Self.normalizedHex(customColorHex).map { "#" + $0 } ?? color.rawValue }
    var hasNote: Bool { !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    static func normalizedHex(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let hex = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard hex.utf8.count == 6, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return hex.uppercased()
    }
    var style: MarkStyle { markStyle ?? .highlight }

    var isDeleted: Bool { deleted == true }
    var length: Int { max(0, endUTF16 - startUTF16) }
    var range: NSRange { NSRange(location: startUTF16, length: length) }

    static func isValidBookKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.count <= maxBookKeyLength
            && validKeyPrefixes.contains { key.hasPrefix($0) }
    }

    var isValid: Bool { isValidDraftTarget && (noteScope == nil || hasNote) }

    // 新建草稿的输入独立保存，目标快照可以暂时没有正文。
    var isValidDraftTarget: Bool {
        guard generation < UInt64.max, tagChanges?.allSatisfy({ Self.tagName($0.key) == $0.key && $0.value.date.timeIntervalSince1970.isFinite }) != false,
              Self.isValidBookKey(bookKey), chapterIndex >= 0,
              customColorHex == nil || Self.normalizedHex(customColorHex) != nil,
              (chapterID?.count ?? 0) <= 1_000, (resourceHref?.utf8.count ?? 0) <= 2_048,
              (sectionTitle?.utf16.count ?? 0) <= 512,
              prefix.utf16.count <= Self.maxContextLength, suffix.utf16.count <= Self.maxContextLength,
              projectionIdentity.utf8.count <= 128, note.utf16.count <= Self.maxNoteLength,
              createdAt.timeIntervalSince1970.isFinite, updatedAt.timeIntervalSince1970.isFinite
        else { return false }
        if let noteScope {
            return startUTF16 == 0 && endUTF16 == 0 && quote.isEmpty && prefix.isEmpty && suffix.isEmpty
                && progression == nil && resourceHref == nil && style == .noteOnly
                && (noteScope == .chapter || (chapterIndex == 0 && chapterID == nil && sectionTitle == nil))
        }
        guard startUTF16 >= 0, endUTF16 > startUTF16, !quote.isEmpty,
              quote.utf16.count <= Self.maxQuoteLength else { return false }
        if let progression {
            guard progression.isFinite, (0...1).contains(progression) else { return false }
        }
        return true
    }

    /// 同一章且范围相交视为重叠；两端的稳定章节 ID 都存在时必须一致。
    static func overlaps(_ lhs: ReaderAnnotation, _ rhs: ReaderAnnotation) -> Bool {
        guard lhs.noteScope == nil, rhs.noteScope == nil, !lhs.isDeleted, !rhs.isDeleted, lhs.bookKey == rhs.bookKey else {
            return false
        }
        if lhs.chapterIndex != rhs.chapterIndex,
           !(lhs.bookKey.hasPrefix("online:") && lhs.chapterID != nil && lhs.chapterID == rhs.chapterID) { return false }
        if let left = lhs.chapterID, let right = rhs.chapterID, left != right { return false }
        return lhs.startUTF16 < rhs.endUTF16 && rhs.startUTF16 < lhs.endUTF16
    }

    /// 旧记录视为第 0 代。同代先比较编辑时间，完全同时的删除优先。
    /// 两端同时恢复或编辑时用稳定编码打破平局，避免互换合并顺序后反复覆盖。
    private func wins(over other: Self) -> Bool {
        if generation != other.generation { return generation > other.generation }
        if updatedAt != other.updatedAt { return updatedAt > other.updatedAt }
        if isDeleted != other.isDeleted { return isDeleted }
        if self == other { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var a = self, b = other
        a.tagChanges = nil
        b.tagChanges = nil
        guard let left = try? encoder.encode(a), let right = try? encoder.encode(b) else { return false }
        return right.lexicographicallyPrecedes(left)
    }

    static func merged(_ local: [String: ReaderAnnotation],
                       _ remote: [String: ReaderAnnotation]) -> [String: ReaderAnnotation] {
        var result = local.filter { $0.key == $0.value.id.uuidString && $0.value.isValid }
        for (key, value) in remote where key == value.id.uuidString && value.isValid {
            guard let previous = result[key] else { result[key] = value; continue }
            guard previous.bookKey == value.bookKey else { continue }
            var winner = value.wins(over: previous) ? value : previous
            if !winner.isDeleted {
                let changes = (previous.tagChanges ?? [:]).merging(value.tagChanges ?? [:]) { $0.merged(with: $1) }
                winner.tagChanges = changes.isEmpty ? nil : changes
            }
            result[key] = winner
        }
        return result
    }

    /// 从章文本中截取标注范围前后的上下文，用于引文歧义时区分重复文本。
    static func context(in text: String, range: NSRange, maximum: Int = 80) -> (prefix: String, suffix: String) {
        let source = text as NSString
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= source.length else {
            return ("", "")
        }
        let beforeStart = max(0, range.location - maximum)
        let afterEnd = min(source.length, NSMaxRange(range) + maximum)
        return (
            source.substring(with: NSRange(location: beforeStart, length: range.location - beforeStart)),
            source.substring(with: NSRange(location: NSMaxRange(range), length: afterEnd - NSMaxRange(range)))
        )
    }
}

/// 把持久化引文重新定位到当前章文本；偏移仍匹配时直接使用，否则按引文和上下文查找。
enum ReaderAnnotationResolver {
    /// 将选区引文（可能含 WebKit 跨段换行）定位回章纯文本的 UTF-16 范围；
    /// 先精确匹配，失败时按去空白文本匹配并严格用去空白 UTF-16 偏移反查原文本起止位置。
    static func locateSelection(quote: String, in text: String, near progression: Double) -> NSRange? {
        let needle = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        if let start = SpeechText.selectedOffset(needle, in: text, near: progression) {
            return NSRange(location: start, length: (needle as NSString).length)
        }
        let compact = String(String.UnicodeScalarView(needle.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0)
        }))
        guard !compact.isEmpty else { return nil }

        var scalars: [Unicode.Scalar] = []
        var offsets: [Int] = []
        var scalarEndOffsets: [Int] = []
        /// 去空白字符串的 UTF-16 位置 → 标量下标，兼顾 BMP 以外的字符。
        var unitToScalar: [Int: Int] = [:]
        var utf16Offset = 0
        var strippedUTF16Offset = 0
        for scalar in text.unicodeScalars {
            let scalarLen = scalar.utf16.count
            if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                for unit in 0..<scalarLen {
                    unitToScalar[strippedUTF16Offset + unit] = scalars.count
                }
                scalars.append(scalar)
                offsets.append(utf16Offset)
                scalarEndOffsets.append(utf16Offset + scalarLen)
                strippedUTF16Offset += scalarLen
            }
            utf16Offset += scalarLen
        }
        let stripped = String(String.UnicodeScalarView(scalars)) as NSString
        let target = compact as NSString
        guard stripped.length > 0, target.length > 0 else { return nil }
        var candidates: [(location: Int, distance: Double)] = []
        var cursor = 0
        while cursor < stripped.length {
            let found = stripped.range(of: target as String,
                                       options: [], range: NSRange(location: cursor, length: stripped.length - cursor))
            guard found.location != NSNotFound else { break }
            candidates.append((found.location, abs(Double(found.location)
                - progression * Double(stripped.length))))
            cursor = NSMaxRange(found)
        }
        guard let best = candidates.min(by: { $0.distance < $1.distance }),
              let startIndex = unitToScalar[best.location],
              let lastIndex = unitToScalar[best.location + target.length - 1] else { return nil }
        let start = offsets[startIndex]
        let end = scalarEndOffsets[lastIndex]
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    /// 返回章节 UTF-16 范围；找不到或有无法区分的多个候选时返回 nil，交给界面标记失效。
    static func resolve(_ annotation: ReaderAnnotation, in text: String) -> NSRange? {
        guard annotation.noteScope == nil else { return nil }
        let source = text as NSString
        let range = annotation.range
        if range.location >= 0, NSMaxRange(range) <= source.length,
           source.substring(with: range) == annotation.quote {
            return range
        }
        let candidates = occurrences(of: annotation.quote, in: source)
        // 同一段落在滚动文本与 XHTML 中可能有不同的换行和缩进。只接受完整引文，
        // 译文已经改变时由调用方保留快照，不能把比例当作可绘制范围。
        if candidates.isEmpty, annotation.bookKey.hasPrefix("online:") || annotation.bookKey.hasPrefix("txt:") {
            return locateSelection(quote: annotation.quote, in: text, near: annotation.progression ?? 0)
        }
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }

        let prefix = annotation.prefix
        let suffix = annotation.suffix
        let expected = annotation.progression.map { Int($0 * Double(source.length)) }
        let scored = candidates.map { candidate -> (range: NSRange, score: Int, distance: Int) in
            let before = source.substring(with: NSRange(location: 0, length: candidate.location))
            let afterStart = NSMaxRange(candidate)
            let after = source.substring(from: afterStart)
            let prefixScore = commonSuffix(before, prefix)
            let suffixScore = commonPrefix(after, suffix)
            let distance = expected.map { abs(candidate.location - $0) } ?? 0
            return (candidate, prefixScore + suffixScore, distance)
        }
        let bestScore = scored.map(\.score).max() ?? 0
        let best = scored.filter { $0.score == bestScore }
        guard !best.isEmpty else { return nil }
        let nearest = best.min { $0.distance < $1.distance }!
        let nearestCount = best.filter { $0.distance == nearest.distance }.count
        return nearestCount == 1 ? nearest.range : nil
    }

    private static func occurrences(of quote: String, in source: NSString) -> [NSRange] {
        guard !quote.isEmpty else { return [] }
        var result: [NSRange] = []
        var cursor = 0
        while cursor < source.length {
            let found = source.range(of: quote, options: [], range: NSRange(location: cursor, length: source.length - cursor))
            guard found.location != NSNotFound else { break }
            result.append(found)
            cursor = NSMaxRange(found)
        }
        return result
    }

    private static func commonPrefix(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs.utf16), right = Array(rhs.utf16)
        var count = 0
        while count < left.count, count < right.count, left[count] == right[count] { count += 1 }
        return count
    }

    private static func commonSuffix(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs.utf16), right = Array(rhs.utf16)
        var count = 0
        while count < left.count, count < right.count,
              left[left.count - 1 - count] == right[right.count - 1 - count] { count += 1 }
        return count
    }
}

// MARK: - 跨书库全局搜索（摘录、笔记与书签）

/// 在本地书库的全部摘录、笔记与书签中按关键词检索，按最近更新时间倒序返回。
enum LibraryGlobalSearch {
    struct AnnotationHit: Identifiable, Equatable, Sendable {
        let id: UUID
        let bookKey: String
        let bookTitle: String
        let chapterIndex: Int
        let noteScope: ReaderAnnotation.NoteScope?
        let quote: String
        let note: String
        let color: ReaderAnnotation.Color
        let customColorHex: String?
        let updatedAt: Date
    }

    struct BookmarkHit: Identifiable, Equatable, Sendable {
        let id: UUID
        let bookKey: String
        let bookTitle: String
        let chapterIndex: Int
        let chapterTitle: String?
        let snippet: String
        let updatedAt: Date
    }

    static func searchAnnotations(
        query: String,
        annotations: [ReaderAnnotation],
        bookTitlesByKey: [String: String],
        limit: Int = 50
    ) -> [AnnotationHit] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return [] }
        return annotations
            .compactMap { item -> AnnotationHit? in
                guard !item.isDeleted, let title = bookTitlesByKey[item.bookKey] else { return nil }
                let matchesQuote = item.quote.localizedCaseInsensitiveContains(keyword)
                let matchesNote = !item.note.isEmpty && item.note.localizedCaseInsensitiveContains(keyword)
                guard matchesQuote || matchesNote else { return nil }
                return AnnotationHit(
                    id: item.id,
                    bookKey: item.bookKey,
                    bookTitle: title,
                    chapterIndex: item.chapterIndex,
                    noteScope: item.noteScope, quote: item.quote,
                    note: item.note,
                    color: item.color, customColorHex: item.customColorHex,
                    updatedAt: item.updatedAt
                )
            }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(limit)
            .map { $0 }
    }

    static func searchBookmarks(
        query: String,
        bookmarks: [ReaderBookmark],
        bookTitlesByKey: [String: String],
        limit: Int = 50
    ) -> [BookmarkHit] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return [] }
        return bookmarks
            .compactMap { item -> BookmarkHit? in
                guard !item.isDeleted, let title = bookTitlesByKey[item.bookKey] else { return nil }
                let matchesSnippet = item.snippet.localizedCaseInsensitiveContains(keyword)
                let matchesChapter = item.chapterTitle?.localizedCaseInsensitiveContains(keyword) == true
                guard matchesSnippet || matchesChapter else { return nil }
                return BookmarkHit(
                    id: item.id,
                    bookKey: item.bookKey,
                    bookTitle: title,
                    chapterIndex: item.chapterIndex,
                    chapterTitle: item.chapterTitle,
                    snippet: item.snippet,
                    updatedAt: item.updatedAt
                )
            }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(limit)
            .map { $0 }
    }
}

/// 输入由单书 Store 按原文位置排序。列表与导出消费同一份结果，避免分享被筛掉的笔记。
struct AnnotationQuery: Equatable, Sendable {
    enum NoteFilter: String, CaseIterable, Sendable { case all = "不限笔记", withNote = "有笔记", withoutNote = "无笔记" }
    enum Order: String, CaseIterable, Sendable { case chapter = "章节顺序", newest = "最新创建", oldest = "最早创建" }
    enum Kind: String, CaseIterable, Sendable { case all = "全部类型", excerpt = "摘录", chapter = "章节笔记", book = "整书笔记" }
    var kind = Kind.all
    var keyword = ""
    var notes = NoteFilter.all
    var order = Order.chapter
    var favoritesOnly = false
    var ink: String?
    var style: ReaderAnnotation.MarkStyle?

    var trimmed: String { keyword.trimmingCharacters(in: .whitespacesAndNewlines) }
    var hasFilters: Bool { kind != .all || notes != .all || favoritesOnly || ink != nil || style != nil }
    var restricted: Bool { hasFilters || !trimmed.isEmpty }

    func results(in items: [ReaderAnnotation]) -> [ReaderAnnotation] {
        let term = trimmed
        let matches = items.filter { item in
            let type: Kind = item.noteScope == .book ? .book : (item.noteScope == .chapter ? .chapter : .excerpt)
            guard kind == .all || kind == type, !item.isDeleted, !favoritesOnly || item.isFavorite,
                  ink == nil || (item.noteScope == nil && item.inkKey == ink),
                  style == nil || (item.noteScope == nil && item.style == style),
                  notes == .all || item.hasNote == (notes == .withNote) else { return false }
            return term.isEmpty || item.quote.localizedStandardContains(term) || item.note.localizedStandardContains(term)
                || item.tags.contains { $0.localizedStandardContains(term) }
        }
        guard order != .chapter else { return matches }
        return matches.sorted { order == .newest ? $0.createdAt > $1.createdAt : $0.createdAt < $1.createdAt }
    }

    static func markdown(_ rows: [ReaderAnnotation], book: String, chapter: (Int) -> String?) -> String {
        var lines = ["# \(book)", ""]
        var previous: String?
        for row in rows {
            let heading = row.noteScope == .book ? "整书笔记"
                : (row.sectionTitle ?? chapter(row.chapterIndex) ?? "第 \(row.chapterIndex + 1) 章")
            let group = "\(row.noteScope == .book)-\(row.chapterIndex)-\(heading)"
            if group != previous {
                lines += ["## " + heading, ""]
                previous = group
            }
            if row.noteScope == nil {
                lines += ["> " + row.quote.replacingOccurrences(of: "\n", with: "\n> "), ""]
            } else if row.noteScope == .chapter {
                lines += ["**章节笔记**", ""]
            }
            if row.hasNote { lines += [row.note, ""] }
        }
        return lines.joined(separator: "\n")
    }
}

/// 保存的摘录始终以创建时的文字为准。只有跳转可以退回比例，绘制必须重新核对引文。
struct ReaderPassage: Identifiable {
    let id = UUID()
    let chapter: Int
    let progression: Double
    let snippet: String
    let annotation: ReaderAnnotation?
    var fromNoteCenter = false

    init(chapter: Int, bookmark: ReaderBookmark?) {
        self.chapter = chapter
        progression = bookmark?.chapterProgression ?? 0
        snippet = bookmark?.snippet ?? ""
        annotation = nil
    }

    init(chapter: Int, annotation: ReaderAnnotation, fromNoteCenter: Bool = false) {
        self.fromNoteCenter = fromNoteCenter
        self.chapter = chapter
        progression = annotation.progression ?? 0
        snippet = annotation.quote
        self.annotation = annotation
    }

    func match(in text: String) -> NSRange? {
        if let annotation { return ReaderAnnotationResolver.resolve(annotation, in: text) }
        guard !snippet.isEmpty else { return nil }
        // 书签摘要可能跨段，分页和滚动使用的换行符不同。
        return ReaderAnnotationResolver.locateSelection(quote: snippet, in: text, near: progression)
    }

    func offset(in text: String) -> Int {
        match(in: text)?.location ?? min(max(0, text.utf16.count - 1), Int(progression * Double(text.utf16.count)))
    }
}

/// 跨书查询按存储身份聚合，标题只参与展示与搜索，不能用来合并同名书。
struct NoteCenterQuery: Equatable, Sendable {
    enum Order: String, CaseIterable, Sendable { case updated = "最近更新", newest = "最新创建", oldest = "最早创建", book = "书籍顺序" }
    var filter = AnnotationQuery()
    var order = Order.updated
    var bookKey: String?
    var source: String?
    var tag: String?

    func results(_ items: [ReaderAnnotation], titles: [String: String], chapters: [UUID: String],
                 sources: [String: String]) -> [ReaderAnnotation] {
        var base = filter
        let term = base.trimmed
        base.keyword = ""
        base.order = .chapter
        // 每本书只匹配一次标题，避免在排序比较器里反复遍历标签历史和比较长书名。
        let matchingBooks = term.isEmpty ? Set<String>() : Set(titles.compactMap { $0.value.localizedStandardContains(term) ? $0.key : nil })
        let matches = base.results(in: items).filter { item in
            guard tag.map({ item.tagChanges?[$0]?.removed == false }) ?? true,
                  bookKey == nil || bookKey == item.bookKey,
                  source == nil || source == sources[item.bookKey] else { return false }
            return term.isEmpty || matchingBooks.contains(item.bookKey) || item.quote.localizedStandardContains(term) || item.note.localizedStandardContains(term)
                || chapters[item.id]?.localizedStandardContains(term) == true
                || item.tags.contains { $0.localizedStandardContains(term) || ("#" + $0).localizedStandardContains(term) }
        }
        var ranks: [String: Int] = [:]
        if order == .book {
            let keys = Set(matches.map(\.bookKey)).sorted { a, b in
                let comparison = (titles[a] ?? "").localizedStandardCompare(titles[b] ?? "")
                return comparison == .orderedSame ? a < b : comparison == .orderedAscending
            }
            for (index, key) in keys.enumerated() { ranks[key] = index }
        }
        let times = order == .updated ? Dictionary(matches.map { ($0.id, $0.organizedAt) }, uniquingKeysWith: max) : [:]
        return matches.sorted { a, b in
            switch order {
            case .updated:
                let left = times[a.id] ?? a.updatedAt, right = times[b.id] ?? b.updatedAt
                if left != right { return left > right }
            case .newest: if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            case .oldest: if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            case .book:
                if a.bookKey != b.bookKey {
                    return (ranks[a.bookKey] ?? 0) < (ranks[b.bookKey] ?? 0)
                }
                if a.chapterIndex != b.chapterIndex { return a.chapterIndex < b.chapterIndex }
                if a.startUTF16 != b.startUTF16 { return a.startUTF16 < b.startUTF16 }
            }
            return a.id.uuidString < b.id.uuidString
        }
    }
}

extension ReaderAnnotation {
    /// 目录更新可能改变下标。已有稳定章节 ID 时找不到即停止，不能误跳到另一章。
    func readingTarget(key: String?, legacy: String?, count: Int, chapterID resolve: (Int) -> String?) -> Self? {
        guard !isDeleted, noteScope != .book, bookKey == key || bookKey == legacy, count > 0 else { return nil }
        var target = self
        if let chapterID {
            guard let index = (0..<count).first(where: { resolve($0) == chapterID }) else { return nil }
            target.chapterIndex = index
        }
        return (0..<count).contains(target.chapterIndex) ? target : nil
    }
}

/// 每轮只保存标识。切换下一条时重新校验可见范围，收藏、标签变化及同步删除即时生效。
struct NoteReviewDeck {
    private var seen = Set<UUID>()
    private(set) var current: UUID?

    mutating func next(in ids: [UUID]) -> UUID? {
        guard !ids.isEmpty else { current = nil; seen.removeAll(); return nil }
        var choices = ids.filter { !seen.contains($0) }
        if choices.isEmpty {
            seen.removeAll()
            choices = ids.count > 1 ? ids.filter { $0 != current } : ids
        }
        current = choices.randomElement()
        if let current { seen.insert(current) }
        return current
    }
}

/// 导出快照不携带文件路径、账号、书籍哈希或同步元数据。仅用存储键分组，不按书名合并。
struct NoteMarkdownExport: Sendable {
    struct Book: Sendable {
        let filename: String
        let text: String
    }
    let books: [Book]
    let count: Int
    var combined: String { books.map(\.text).joined(separator: "\n\n---\n\n") }

    init(_ rows: [ReaderAnnotation], titles: [String: String], chapters: [UUID: String]) {
        let active = rows.filter { !$0.isDeleted }
        count = active.count
        let groups = Dictionary(grouping: active, by: \.bookKey)
        var seen = Set<String>()
        let keys = active.map(\.bookKey).filter { seen.insert($0).inserted }
        books = keys.enumerated().map { index, key in
            let raw = (titles[key] ?? "").components(separatedBy: .newlines).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            let title = raw.isEmpty ? "未找到原书" : raw
            // 序号防止同名文件冲突。按 UTF-8 字节限制文件名，保留完整字符。
            var stem = ""
            for ch in title {
                let part = String(ch)
                guard stem.utf8.count + part.utf8.count <= 160 else { break }
                stem += part.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)) == nil ? part : "_"
            }
            let name = String(format: "%02d ", index + 1) + (stem.isEmpty ? "笔记" : stem) + ".md"
            let sorted = (groups[key] ?? []).sorted { a, b in
                if (a.noteScope == .book) != (b.noteScope == .book) { return a.noteScope == .book }
                if a.chapterIndex != b.chapterIndex { return a.chapterIndex < b.chapterIndex }
                if a.startUTF16 != b.startUTF16 { return a.startUTF16 < b.startUTF16 }
                return a.id.uuidString < b.id.uuidString
            }
            var lines = ["# " + title, ""]
            var previous: String?
            for item in sorted {
                let chapter = chapters[item.id] ?? item.sectionTitle ?? "第 \(item.chapterIndex + 1) 章"
                let heading = item.noteScope == .book ? "整书笔记" : chapter.components(separatedBy: .newlines).joined(separator: " ")
                let section = item.noteScope == .book ? "book" : "\(item.chapterIndex)|\(heading)"
                if previous != section { lines += ["## " + heading, ""]; previous = section }
                else { lines += ["---", ""] }
                if item.noteScope == nil {
                    let text = item.quote.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                    lines += ["> " + text.replacingOccurrences(of: "\n", with: "\n> "), ""]
                } else if item.noteScope == .chapter { lines += ["**章节笔记**", ""] }
                if item.hasNote { lines += [item.note, ""] }
                if !item.tags.isEmpty { lines += [item.tags.map { "#" + $0 }.joined(separator: "  "), ""] }
            }
            return Book(filename: name, text: lines.joined(separator: "\n"))
        }
    }
}
