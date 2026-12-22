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
    /// 旧索引、草稿和 WebDAV 记录没有样式字段，继续按原有底色高亮展示。
    var markStyle: MarkStyle? = nil
    // 保留原有五色枚举作为旧客户端的回退值，精确 RGB 独立随标注同步。
    var customColorHex: String? = nil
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

    var isValid: Bool {
        guard Self.isValidBookKey(bookKey), chapterIndex >= 0,
              customColorHex == nil || Self.normalizedHex(customColorHex) != nil,
              (chapterID?.count ?? 0) <= 1_000, (resourceHref?.utf8.count ?? 0) <= 2_048,
              startUTF16 >= 0, endUTF16 > startUTF16,
              !quote.isEmpty, quote.utf16.count <= Self.maxQuoteLength,
              prefix.utf16.count <= Self.maxContextLength, suffix.utf16.count <= Self.maxContextLength,
              projectionIdentity.utf8.count <= 128, note.utf16.count <= Self.maxNoteLength,
              createdAt.timeIntervalSince1970.isFinite, updatedAt.timeIntervalSince1970.isFinite
        else { return false }
        if let progression {
            guard progression.isFinite, (0...1).contains(progression) else { return false }
        }
        return true
    }

    /// 同一章且范围相交视为重叠；两端的稳定章节 ID 都存在时必须一致。
    static func overlaps(_ lhs: ReaderAnnotation, _ rhs: ReaderAnnotation) -> Bool {
        guard !lhs.isDeleted, !rhs.isDeleted, lhs.bookKey == rhs.bookKey, lhs.chapterIndex == rhs.chapterIndex else {
            return false
        }
        if let left = lhs.chapterID, let right = rhs.chapterID, left != right { return false }
        return lhs.startUTF16 < rhs.endUTF16 && rhs.startUTF16 < lhs.endUTF16
    }

    /// 按 ID 合并，较新的修改或删除墓碑胜出；时间相同时保留本机。
    static func merged(_ local: [String: ReaderAnnotation],
                       _ remote: [String: ReaderAnnotation]) -> [String: ReaderAnnotation] {
        var result = local.filter { $0.key == $0.value.id.uuidString && $0.value.isValid }
        for (key, value) in remote where key == value.id.uuidString && value.isValid {
            if value.updatedAt > (result[key]?.updatedAt ?? .distantPast) { result[key] = value }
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
        let source = text as NSString
        let range = annotation.range
        if range.location >= 0, NSMaxRange(range) <= source.length,
           source.substring(with: range) == annotation.quote {
            return range
        }
        let candidates = occurrences(of: annotation.quote, in: source)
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
                    quote: item.quote,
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
