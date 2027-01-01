// SPDX-License-Identifier: GPL-3.0-only
import Combine
import Foundation

/// 阅读器标注（摘录/高亮与笔记）。由 ReaderSettings 持有并注入各引擎与标注列表；
/// 同步通过 App 适配读取同一实例。保存在 Application Support/Annotations/annotations.json。
/// `directory` 为 nil 时只在内存中保存（测试与未注入的组装使用）。
@MainActor
final class ReaderAnnotationStore: ObservableObject {
    static let maxPerBook = 1_000
    @Published private(set) var records: [String: ReaderAnnotation] = [:]
    // 目录名称只作本机展示快照。独立于正文记录，补齐旧数据不会改变同步时间或草稿冲突判定。
    struct SourceLabel: Codable, Equatable {
        let book: String
        let chapter: String?
    }
    private(set) var sourceLabels: [String: SourceLabel] = [:]
    private var labelsURL: URL? { fileURL?.deletingLastPathComponent().appendingPathComponent("source-labels.json") }

    func rememberSources(_ items: [ReaderAnnotation], title: String, chapter: (ReaderAnnotation) -> String?) {
        guard !title.isEmpty, !items.isEmpty else { return }
        var changed = false
        for item in items where !item.isDeleted {
            let id = item.id.uuidString
            let label = SourceLabel(book: title, chapter: item.sectionTitle ?? chapter(item) ?? sourceLabels[id]?.chapter)
            if sourceLabels[id] != label { sourceLabels[id] = label; changed = true }
        }
        if changed { persistLabels() }
    }

    private func persistLabels() {
        guard let labelsURL else { return }
        // 缓存可从书籍重建，写入失败不能阻断笔记保存。
        try? JSONEncoder().encode(sourceLabels).write(to: labelsURL, options: .atomic)
    }

    /// 仅保存本机从有效记录变为删除状态时的快照。已有同步删除标记不会被反向导入。
    struct Recovery: Codable, Identifiable, Hashable {
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
        enum Reason: String, Codable { case manual, batch, replaced, synced, backup }
        let item: ReaderAnnotation
        let source: SourceLabel?
        let deletedAt: Date
        let reason: Reason
        var id: UUID { item.id }
    }

    enum RecoveryError: LocalizedError {
        case conflict, unreadable, stale, longNote
        var errorDescription: String? {
            switch self {
            case .longNote: "引文和笔记合并后超出长度限制。已保留快照，请复制后另行整理。"
            case .conflict: "原位置已有其他标注。未覆盖现有内容，这条记录仍在回收站中。"
            case .unreadable: "暂时无法读取本机回收站，为保护已有记录，本次操作未写入。"
            case .stale: "这条记录已发生变化，请重新查看回收站。"
            }
        }
    }

    private var recoveryURL: URL? { fileURL?.deletingLastPathComponent().appendingPathComponent("recovery.json") }
    private(set) var recoveryReadFailed = false
    @Published private(set) var recoveries: [String: Recovery] = [:]
    @Published private(set) var undoEntries: [Recovery] = []
    var undoEntry: Recovery? { undoEntries.first }
    private var undoTimer: Task<Void, Never>?

    private func readRecoveries() {
        guard let recoveryURL, FileManager.default.fileExists(atPath: recoveryURL.path) else { return }
        do {
            let saved = try JSONDecoder().decode([String: Recovery].self, from: Data(contentsOf: recoveryURL))
            var valid = [String: Recovery]()
            for (key, entry) in saved {
                guard key == entry.item.id.uuidString, entry.item.isValid, !entry.item.isDeleted,
                      entry.deletedAt.timeIntervalSince1970.isFinite else { throw RecoveryError.unreadable }
                guard let record = records[key], record.bookKey == entry.item.bookKey else { continue }
                // 主索引为准。写删除前或恢复后强退留下的多余快照不能再次出现。
                if record.isDeleted { valid[key] = entry }
                else if sourceLabels[key] == nil { sourceLabels[key] = entry.source }
            }
            recoveries = valid
        } catch { recoveryReadFailed = true }
    }

    private func writeRecoveries(_ entries: [String: Recovery]) throws {
        guard !recoveryReadFailed else { throw RecoveryError.unreadable }
        if let recoveryURL {
            try JSONEncoder().encode(entries).write(to: recoveryURL, options: .atomic)
        }
    }

    static let retentionOptions = [7, 15, 30, 60, 90, 0]
    @Published private(set) var retentionDays = 30
    static func durationTitle(_ days: Int) -> String { days == 0 ? "永久保留" : "\(days) 天" }

    func remainingDays(_ entry: Recovery, now: Date = Date(), days: Int? = nil) -> Int? {
        let duration = days ?? retentionDays
        guard duration > 0 else { return nil }
        let elapsed = min(Double(duration), max(0, now.timeIntervalSince(entry.deletedAt) / 86_400))
        return duration - Int(elapsed)
    }

    func expired(days: Int, now: Date = Date()) -> Set<Recovery> {
        Set(recoveries.values.filter { remainingDays($0, now: now, days: days) == 0 })
    }

    // 必须先核对预览，再落盘清理，最后才改变偏好。确认期间有新增到期项时要求重新确认。
    func setRetention(_ days: Int, confirming expected: Set<Recovery>, now: Date = Date()) throws {
        guard Self.retentionOptions.contains(days), !recoveryReadFailed else { throw RecoveryError.unreadable }
        guard expired(days: days, now: now) == expected else { throw RecoveryError.stale }
        try purge(expected)
        retentionDays = days
        preferences?.set(days, forKey: SettingsKey.noteRecoveryDays)
    }

    func cleanExpired(now: Date = Date()) throws {
        try purge(expired(days: retentionDays, now: now))
    }

    /// 只清理本机恢复文件。清空不能移除同步墓碑，否则离线设备可能把删除过的正文带回来。
    func purge(_ entries: Set<Recovery>) throws {
        guard !entries.isEmpty else { return }
        var remaining = recoveries
        for entry in entries {
            guard remaining.removeValue(forKey: entry.id.uuidString) == entry else { throw RecoveryError.stale }
        }
        try writeRecoveries(remaining)
        recoveries = remaining
        if undoEntries.contains(where: { entries.contains($0) }) { cancelUndo() }
    }

    private func cancelUndo() {
        undoTimer?.cancel()
        undoEntries = []
    }

    private func offerUndo(_ entries: [Recovery]) {
        undoTimer?.cancel()
        undoEntries = entries
        undoTimer = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
            self?.undoEntries = []
        }
    }

    func removeSelection(_ rows: [ReaderAnnotation], labels: [UUID: SourceLabel], now: Date = Date()) throws {
        guard !rows.isEmpty, rows.allSatisfy({ annotation(id: $0.id) == $0 }) else { throw RecoveryError.stale }
        var next = records
        for var item in rows {
            try item.transition(deleting: true, after: item, at: now)
            next[item.id.uuidString] = item
        }
        try save(next, reason: rows.count > 1 ? .batch : .manual, labels: labels)
    }

    struct RestorePlan {
        let ready: [Recovery]
        let conflicts: [Recovery]
        let limited: [Recovery]
    }

    func conflictingNotes(_ entry: Recovery) -> [ReaderAnnotation] {
        guard entry.item.noteScope == nil else { return [] }
        return conflicts(for: entry.item)
    }

    /// 一批旧快照之间也可能互相重叠。双方都留在回收站，避免按数组顺序擅自决定保留哪个版本。
    func plan(_ entries: [Recovery]) throws -> RestorePlan {
        guard Set(entries.map(\.id)).count == entries.count else { throw RecoveryError.stale }
        let live = Dictionary(grouping: records.values.filter { !$0.isDeleted }, by: \.bookKey)
        let grouped = Dictionary(grouping: entries, by: { $0.item.bookKey })
        var blocked = Set<UUID>()
        for entry in entries {
            let key = entry.id.uuidString
            guard recoveries[key] == entry, let marker = records[key], marker.isDeleted,
                  marker.bookKey == entry.item.bookKey else { throw RecoveryError.stale }
            let item = entry.item
            guard item.noteScope == nil else { continue }
            if live[item.bookKey]?.contains(where: { ReaderAnnotation.overlaps(item, $0) }) == true ||
                grouped[item.bookKey]?.contains(where: { $0.id != item.id && ReaderAnnotation.overlaps(item, $0.item) }) == true {
                blocked.insert(entry.id)
            }
        }
        var counts = live.mapValues(\.count)
        var ready = [Recovery](), limited = [Recovery]()
        for entry in entries where !blocked.contains(entry.id) {
            let book = entry.item.bookKey
            if counts[book, default: 0] >= Self.maxPerBook { limited.append(entry); continue }
            counts[book, default: 0] += 1
            ready.append(entry)
        }
        return RestorePlan(ready: ready, conflicts: entries.filter { blocked.contains($0.id) }, limited: limited)
    }

    func restore(_ entry: Recovery, now: Date = Date()) throws {
        try restoreSelection([entry], now: now)
    }

    func restoreSelection(_ entries: [Recovery], now: Date = Date()) throws {
        let checked = try plan(entries)
        guard checked.conflicts.isEmpty else { throw RecoveryError.conflict }
        guard checked.limited.isEmpty else { throw ReaderAnnotationError.tooMany }
        var next = records
        for entry in checked.ready {
            var restored = entry.item
            let key = entry.id.uuidString
            guard let marker = next[key] else { throw RecoveryError.stale }
            try restored.transition(deleting: false, after: marker, at: now)
            next[key] = restored
        }
        try save(next)
    }

    /// 用原 UUID 将快照恢复成无范围的章节笔记。一次提交完成，重试不会生成重复记录。
    func restoreAsChapter(_ entry: Recovery, comparing expected: [ReaderAnnotation], now: Date = Date()) throws {
        let key = entry.id.uuidString
        guard recoveries[key] == entry, let marker = records[key], marker.isDeleted,
              marker.bookKey == entry.item.bookKey, entry.item.noteScope == nil,
              !expected.isEmpty, conflictingNotes(entry) == expected else { throw RecoveryError.stale }
        var note = entry.item
        guard annotations(for: note.bookKey).count < Self.maxPerBook else { throw ReaderAnnotationError.tooMany }
        let combined = "「\(note.quote)」" + (note.hasNote ? "\n\n" + note.note : "")
        guard combined.utf16.count <= ReaderAnnotation.maxNoteLength else { throw RecoveryError.longNote }
        note.note = combined
        note.noteScope = .chapter
        note.sectionTitle = entry.source?.chapter.map { String($0.prefix(256)) } ?? note.sectionTitle
        note.quote = ""; note.prefix = ""; note.suffix = ""
        note.startUTF16 = 0; note.endUTF16 = 0
        note.resourceHref = nil; note.progression = nil; note.markStyle = .noteOnly
        try note.transition(deleting: false, after: marker, at: now)
        guard note.isValid else { throw RecoveryError.longNote }
        var next = records
        next[key] = note
        try save(next)
    }

    private let fileURL: URL?
    // 草稿单独通知列表，输入时不触发标注渲染或 WebDAV 自动同步。
    let drafts: AnnotationDraftLibrary

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Annotations", isDirectory: true)
    }

    private let preferences: UserDefaults?

    var lastCustomHex: String {
        ReaderAnnotation.normalizedHex(preferences?.string(forKey: SettingsKey.annotationCustomColorHex)) ?? "559775"
    }

    var favoriteColors: [String] {
        var seen = Set<String>()
        return (preferences?.stringArray(forKey: SettingsKey.annotationFavoriteColors) ?? [])
            .compactMap(ReaderAnnotation.normalizedHex).filter { seen.insert($0).inserted }
    }

    func toggleFavorite(_ raw: String) {
        guard let hex = ReaderAnnotation.normalizedHex(raw) else { return }
        var favorites = favoriteColors
        if let index = favorites.firstIndex(of: hex) { favorites.remove(at: index) }
        else { favorites.insert(hex, at: 0) }
        preferences?.set(favorites, forKey: SettingsKey.annotationFavoriteColors)
    }

    init(directory: URL? = nil, preferences: UserDefaults? = nil) {
        self.preferences = preferences
        drafts = AnnotationDraftLibrary(directory: directory?.appendingPathComponent("Drafts", isDirectory: true))
        fileURL = directory?.appendingPathComponent("annotations.json")
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: ReaderAnnotation].self, from: data) {
            records = saved.filter { $0.key == $0.value.id.uuidString && $0.value.isValid }
            if let labelsURL, let data = try? Data(contentsOf: labelsURL),
               let saved = try? JSONDecoder().decode([String: SourceLabel].self, from: data) {
                sourceLabels = saved.filter { records[$0.key]?.isDeleted == false }
            }
        }
        readRecoveries()
        if let days = preferences?.object(forKey: SettingsKey.noteRecoveryDays) as? Int,
           Self.retentionOptions.contains(days) { retentionDays = days }
        // 启动时清理失败保留快照，进入回收站时再尝试并显示错误。
        try? cleanExpired()
    }

    /// 一本书未删除的标注，按章节与章内起点排序。
    func annotations(for bookKey: String) -> [ReaderAnnotation] {
        records.values.filter { $0.bookKey == bookKey && !$0.isDeleted }.sorted {
            if ($0.noteScope == .book) != ($1.noteScope == .book) { return $0.noteScope == .book }
            return ($0.chapterIndex, $0.startUTF16, $0.createdAt) < ($1.chapterIndex, $1.startUTF16, $1.createdAt)
        }
    }

    func annotations(for bookKey: String, chapter: Int, chapterID: String? = nil) -> [ReaderAnnotation] {
        annotations(for: bookKey).filter { item in
            guard item.noteScope == nil else { return false }
            if bookKey.hasPrefix("online:"), let chapterID { return item.chapterID == chapterID }
            return item.chapterIndex == chapter
        }
    }

    func annotation(id: UUID) -> ReaderAnnotation? {
        records[id.uuidString].flatMap { $0.isDeleted ? nil : $0 }
    }

    /// 选区在打开面板时固定。预览不写文件，也不发出同步变更。
    struct Draft: Identifiable, Codable, Equatable {
        let value: ReaderAnnotation
        let editing: Bool
        let conflicts: [ReaderAnnotation]
        var id: UUID { value.id }

        init(editing value: ReaderAnnotation) {
            self.value = value
            editing = true
            conflicts = []
        }

        fileprivate init(new value: ReaderAnnotation, conflicts: [ReaderAnnotation]) {
            self.value = value
            editing = false
            self.conflicts = conflicts
        }
    }

    func prepare(bookKey: String, chapterIndex: Int, chapterID: String? = nil, resourceHref: String? = nil,
                 progression: Double? = nil, range: NSRange, quote: String, chapterText: String? = nil,
                 projectionIdentity: String, now: Date = Date()) throws -> Draft {
        guard ReaderAnnotation.isValidBookKey(bookKey),
              chapterIndex >= 0, range.location >= 0, range.length > 0,
              !quote.isEmpty, quote.utf16.count <= ReaderAnnotation.maxQuoteLength,
              range.location <= Int.max - range.length,
              projectionIdentity.utf8.count <= 128
        else { throw ReaderAnnotationError.invalidSelection }
        if let chapterText {
            guard NSMaxRange(range) <= (chapterText as NSString).length else {
                throw ReaderAnnotationError.invalidSelection
            }
        }
        let context: (prefix: String, suffix: String)
        if let chapterText {
            context = ReaderAnnotation.context(in: chapterText, range: range)
        } else {
            context = ("", "")
        }
        let start = range.location
        let end = NSMaxRange(range)
        var candidate = ReaderAnnotation(
            id: UUID(), bookKey: bookKey, chapterIndex: chapterIndex, chapterID: chapterID,
            resourceHref: resourceHref, progression: progression,
            startUTF16: start, endUTF16: end,
            quote: quote, prefix: context.prefix, suffix: context.suffix,
            projectionIdentity: projectionIdentity, color: .yellow, note: "",
            createdAt: now, updatedAt: now
        )
        if let name = preferences?.string(forKey: SettingsKey.annotationColor), let color = ReaderAnnotation.Color(rawValue: name) {
            candidate.color = color
        } else if preferences?.string(forKey: SettingsKey.annotationColor) == "custom" {
            candidate.customColorHex = lastCustomHex
        }
        if let name = preferences?.string(forKey: SettingsKey.annotationStyle), let style = ReaderAnnotation.MarkStyle(rawValue: name), style != .highlight {
            candidate.markStyle = style
        }
        guard candidate.isValid else { throw ReaderAnnotationError.invalidSelection }
        let existing = conflicts(for: candidate)
        if let same = existing.first(where: {
            $0.range == candidate.range && $0.chapterID == candidate.chapterID && $0.quote == candidate.quote
        }) {
            return Draft(editing: same)
        }
        return Draft(new: candidate, conflicts: existing)
    }

    /// 章节信息在开始撰写时固定，续写草稿时不会跟随阅读进度漂移。
    func prepareNote(bookKey: String, chapter: Int? = nil, chapterID: String? = nil, title: String? = nil) throws -> Draft {
        let now = Date()
        let value = ReaderAnnotation(
            id: UUID(), bookKey: bookKey, chapterIndex: chapter ?? 0, chapterID: chapter == nil ? nil : chapterID,
            resourceHref: nil, progression: nil, startUTF16: 0, endUTF16: 0, quote: "", prefix: "", suffix: "",
            projectionIdentity: "", color: .yellow, note: "", createdAt: now, updatedAt: now, deleted: nil,
            markStyle: .noteOnly, noteScope: chapter == nil ? .book : .chapter,
            sectionTitle: chapter == nil ? nil : title.map { String($0.prefix(256)) })
        guard value.isValidDraftTarget else { throw ReaderAnnotationError.invalidSelection }
        return Draft(new: value, conflicts: [])
    }

    func hasConflict(_ entry: Recovery) -> Bool {
        guard entry.item.noteScope == nil else { return false }
        return records.values.contains { ReaderAnnotation.overlaps(entry.item, $0) }
    }

    private func conflicts(for candidate: ReaderAnnotation) -> [ReaderAnnotation] {
        annotations(for: candidate.bookKey, chapter: candidate.chapterIndex, chapterID: candidate.chapterID)
            .filter { ReaderAnnotation.overlaps(candidate, $0) }
    }

    /// 快捷高亮不传笔记，只有明确编辑时才允许把已有笔记清空。
    @discardableResult
    func add(bookKey: String, chapterIndex: Int, chapterID: String? = nil, resourceHref: String? = nil,
             progression: Double? = nil, range: NSRange, quote: String, chapterText: String? = nil,
             projectionIdentity: String, color: ReaderAnnotation.Color? = nil,
             note: String? = nil, now: Date = Date()) throws -> ReaderAnnotation {
        let draft = try prepare(bookKey: bookKey, chapterIndex: chapterIndex, chapterID: chapterID,
                                resourceHref: resourceHref, progression: progression, range: range, quote: quote,
                                chapterText: chapterText, projectionIdentity: projectionIdentity, now: now)
        return try commit(draft, color: color ?? draft.value.color, note: note ?? draft.value.note, customHex: color == nil ? draft.value.customColorHex : nil, now: now)
    }

    /// 重新核对用户看到的完整记录，避免确认期间的同步修改或新重叠被覆盖。
    @discardableResult
    func commit(_ draft: Draft, color: ReaderAnnotation.Color, note: String,
                style: ReaderAnnotation.MarkStyle? = nil, customHex: String? = nil, replace: Bool = false, now: Date = Date()) throws -> ReaderAnnotation {
        guard note.utf16.count <= ReaderAnnotation.maxNoteLength else { throw ReaderAnnotationError.invalidNote }
        guard draft.value.isValidDraftTarget, !draft.value.isDeleted,
              !draft.editing || draft.conflicts.isEmpty else { throw ReaderAnnotationError.invalidSelection }
        let chosen = draft.value.noteScope == nil ? (style ?? draft.value.style) : .noteOnly
        guard chosen != .noteOnly || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReaderAnnotationError.emptyNote
        }
        let hex = ReaderAnnotation.normalizedHex(customHex)
        guard customHex == nil || hex != nil else { throw ReaderAnnotationError.invalidSelection }
        var candidate = draft.value
        if draft.editing {
            // 草稿可能早于收藏或标签整理，保留最新元数据，正文等仍须完整匹配。
            guard let current = annotation(id: candidate.id) else { throw ReaderAnnotationError.changed }
            // 收藏再取消时只有时间发生变化，不能因此阻止续写。
            candidate.favorite = current.favorite
            candidate.tagChanges = current.tagChanges
            candidate.updatedAt = current.updatedAt
            guard current == candidate else { throw ReaderAnnotationError.changed }
            if candidate.color == color && candidate.customColorHex == hex && candidate.note == note && candidate.style == chosen { return candidate }
        } else {
            guard draft.conflicts.isEmpty || replace else { throw ReaderAnnotationError.overlap }
            guard records[candidate.id.uuidString] == nil, conflicts(for: candidate) == draft.conflicts else {
                throw ReaderAnnotationError.changed
            }
            guard annotations(for: candidate.bookKey).count - draft.conflicts.count < Self.maxPerBook else {
                throw ReaderAnnotationError.tooMany
            }
        }
        // 删除墓碑与新标注一次原子写入，写入失败时内存仍是原记录。
        var next = records
        for var item in draft.conflicts {
            try item.transition(deleting: true, after: item, at: now)
            next[item.id.uuidString] = item
        }
        candidate.color = color
        candidate.customColorHex = hex
        candidate.markStyle = chosen == .highlight ? nil : chosen
        candidate.note = note
        candidate.updatedAt = draft.editing ? max(now, candidate.updatedAt.addingTimeInterval(0.001)) : now
        next[candidate.id.uuidString] = candidate
        try save(next, reason: .replaced)
        // 只有成功创建或主动调整样式时才记忆，单纯修改旧笔记不影响下一次选择。
        if candidate.noteScope == nil, !draft.editing || color != draft.value.color || hex != draft.value.customColorHex || chosen != draft.value.style {
            if let hex { preferences?.set(hex, forKey: SettingsKey.annotationCustomColorHex) }
            preferences?.set(hex == nil ? color.rawValue : "custom", forKey: SettingsKey.annotationColor)
            preferences?.set(chosen.rawValue, forKey: SettingsKey.annotationStyle)
        }
        return candidate
    }

    func toggleFavorite(_ original: ReaderAnnotation, now: Date = Date()) throws {
        try organize([original], favorite: !original.isFavorite, now: now)
    }

    /// 对选择时的记录快照做整批校验，避免同步或其他编辑后把过期状态写回去。
    func organize(_ originals: [ReaderAnnotation], adding: Set<String> = [], removing: Set<String> = [],
                  favorite: Bool? = nil, now: Date = Date()) throws {
        let additions = try Set(adding.map { raw -> String in
            guard let name = ReaderAnnotation.tagName(raw) else { throw NoteTagError.invalid }
            return name
        })
        guard additions.isDisjoint(with: removing) else { throw NoteTagError.invalid }
        var next = records
        for original in originals {
            guard annotation(id: original.id) == original else { throw ReaderAnnotationError.changed }
            var item = original
            if let favorite, favorite != item.isFavorite {
                item.favorite = favorite ? true : nil
                item.updatedAt = max(now, item.updatedAt.addingTimeInterval(0.001))
            }
            for name in additions.union(removing) {
                let remove = removing.contains(name)
                let prior = item.tagChanges?[name]
                guard (prior?.removed ?? true) != remove else { continue }
                // 本机明确的下一步操作应晚于已看到的版本，即使设备时钟稍有偏差。
                let date = max(now, prior?.date.addingTimeInterval(0.001) ?? now)
                if item.tagChanges == nil { item.tagChanges = [:] }
                item.tagChanges?[name] = .init(date: date, removed: remove)
            }
            if item != original { next[item.id.uuidString] = item }
        }
        try save(next)
    }

    /// 标签目录从仍然存在的笔记派生。改名、合并、删除都只更新关联，不删除笔记。
    func renameTag(_ old: String, to raw: String?, expected: [ReaderAnnotation]? = nil, now: Date = Date()) throws {
        let name = raw.flatMap(ReaderAnnotation.tagName)
        if raw != nil && name == nil { throw NoteTagError.invalid }
        if name == old { return }
        let affected = records.values.filter { !$0.isDeleted && $0.tagChanges?[old]?.removed == false }
        if let expected {
            guard Set(expected.map(\.id)) == Set(affected.map(\.id)),
                  expected.allSatisfy({ annotation(id: $0.id) == $0 }) else { throw ReaderAnnotationError.changed }
        }
        try organize(affected, adding: Set([name].compactMap { $0 }), removing: [old], now: now)
    }

    enum NoteTagError: LocalizedError {
        case invalid
        var errorDescription: String? { "请输入 1～24 个字符的标签名，不含换行或控制字符。" }
    }

    func removeUnchanged(_ original: ReaderAnnotation, source: SourceLabel? = nil) throws {
        guard annotation(id: original.id) == original else { throw ReaderAnnotationError.changed }
        try remove([original.id], source: source)
    }

    func update(_ id: UUID, color: ReaderAnnotation.Color? = nil, note: String? = nil,
                now: Date = Date()) throws {
        guard let value = annotation(id: id) else { throw ReaderAnnotationError.changed }
        try commit(Draft(editing: value), color: color ?? value.color, note: note ?? value.note, customHex: color == nil ? value.customColorHex : nil, now: now)
    }

    func remove(_ id: UUID, now: Date = Date()) throws {
        try remove([id], now: now)
    }

    func remove(_ ids: [UUID], now: Date = Date(), source: SourceLabel? = nil) throws {
        var next = records
        for id in ids {
            guard var annotation = next[id.uuidString], !annotation.isDeleted else { continue }
            try annotation.transition(deleting: true, after: annotation, at: now)
            next[id.uuidString] = annotation
        }
        try save(next, source: source)
    }

    func applySynced(_ remote: [String: ReaderAnnotation]) throws {
        try save(ReaderAnnotation.merged(records, remote), reason: .synced)
    }

    /// 整库备份的额外文件只随用户导出的 ZIP 携带，绝不加入 WebDAV 清单。
    /// 仅恢复从未见过的删除记录。已清空的本机快照、已有快照或已恢复的记录均不被旧备份覆盖。
    func applyBackup(_ imported: [String: ReaderAnnotation], snapshots: [String: Recovery],
                     now: Date = Date()) throws {
        let next = ReaderAnnotation.merged(records, imported)
        var fresh = [String: Recovery]()
        for (key, entry) in snapshots {
            guard records[key] == nil, let marker = next[key], marker.isDeleted,
                  marker.id == entry.id, marker.bookKey == entry.item.bookKey, entry.item.isValid,
                  !entry.item.isDeleted, entry.item.generation < marker.generation,
                  entry.deletedAt.timeIntervalSince1970.isFinite,
                  remainingDays(entry, now: now) != 0 else { continue }
            fresh[key] = entry
        }
        try save(next, reason: .backup, importedSnapshots: fresh)
    }

    private func save(_ next: [String: ReaderAnnotation], reason: Recovery.Reason = .manual,
                      source: SourceLabel? = nil, labels: [UUID: SourceLabel] = [:],
                      importedSnapshots: [String: Recovery] = [:]) throws {
        guard next != records else { return }
        var staged = recoveries.merging(importedSnapshots) { current, _ in current }
        var added = [Recovery]()
        for (key, old) in records where !old.isDeleted {
            guard let marker = next[key], marker.isDeleted, marker.bookKey == old.bookKey else { continue }
            let entry = Recovery(item: old, source: labels[old.id] ?? source ?? sourceLabels[key], deletedAt: reason == .synced || reason == .backup ? Date() : marker.updatedAt, reason: reason)
            staged[key] = entry
            added.append(entry)
        }
        if let fileURL {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // 先保护内容，后提交删除。任一步失败均不发布内存变更；重启按主索引排除未提交的快照。
            if !added.isEmpty || !importedSnapshots.isEmpty { try writeRecoveries(staged) }
            try JSONEncoder().encode(next).write(to: fileURL, options: .atomic)
        }
        let oldLabels = sourceLabels
        sourceLabels = sourceLabels.filter { next[$0.key]?.isDeleted == false }
        for (key, entry) in staged where next[key]?.isDeleted == false && next[key]?.bookKey == entry.item.bookKey {
            sourceLabels[key] = entry.source
        }
        if sourceLabels != oldLabels { persistLabels() }
        let retained = staged.filter { next[$0.key]?.isDeleted == true && next[$0.key]?.bookKey == $0.value.item.bookKey }
        // 恢复已提交后才能清理副本。清理失败不会回滚已经恢复的笔记。
        if retained.count != staged.count { try? writeRecoveries(retained) }
        if retained != recoveries { recoveries = retained }
        records = next
        if undoEntries.contains(where: { retained[$0.id.uuidString] != $0 }) { cancelUndo() }
        if (reason == .manual || reason == .batch) && !added.isEmpty { offerUndo(added) }
    }
}

enum ReaderAnnotationError: LocalizedError {
    case invalidSelection, invalidNote, tooMany, overlap, changed, emptyNote

    var errorDescription: String? {
        switch self {
        case .emptyNote: "请先输入笔记内容。"
        case .overlap: "选区与已有标注重叠，请先确认要替换的内容。"
        case .changed: "原标注已变更或被删除。请复制要保留的笔记，再重新打开标注。"
        case .invalidSelection: "无法保存这段标注，请重新选择正文。"
        case .invalidNote: "笔记过长，请缩短后重试。"
        case .tooMany: "本书的摘录与笔记数量已达上限。"
        }
    }
}


/// 每个选区一份本机草稿。保留开始编辑时的原记录与冲突快照，不能用重启后的新版本替换校验依据。
@MainActor
final class AnnotationDraftLibrary: ObservableObject {
    struct Entry: Codable, Identifiable, Equatable {
        let target: ReaderAnnotationStore.Draft
        let note: String
        let color: ReaderAnnotation.Color
        let modified: Date
        var style: ReaderAnnotation.MarkStyle? = nil
        var customColorHex: String? = nil
        var id: UUID { target.id }
    }

    private let directory: URL?
    @Published private var entries: [UUID: Entry] = [:]

    init(directory: URL?) {
        self.directory = directory
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return }
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let entry = try? JSONDecoder().decode(Entry.self, from: data),
                  file.lastPathComponent == entry.id.uuidString + ".json",
                  entry.target.value.isValidDraftTarget, !entry.target.value.isDeleted else { continue }
            entries[entry.id] = entry
        }
    }

    func all(for bookKey: String) -> [Entry] {
        entries.values.filter { $0.target.value.bookKey == bookKey }.sorted { $0.modified > $1.modified }
    }

    func matching(_ target: ReaderAnnotationStore.Draft) -> Entry? {
        let value = target.value
        // 已保存标注以 ID 为准。新选区每次都会生成 UUID，必须再比对书、章节、范围与引文。
        if let entry = entries[target.id], entry.target.value.bookKey == value.bookKey { return entry }
        guard !target.editing, value.noteScope == nil else { return nil }
        return all(for: value.bookKey).first {
            let old = $0.target.value
            return !$0.target.editing && old.chapterIndex == value.chapterIndex && old.chapterID == value.chapterID
                && old.resourceHref == value.resourceHref && old.range == value.range && old.quote == value.quote
                && old.projectionIdentity == value.projectionIdentity
        }
    }

    func save(_ target: ReaderAnnotationStore.Draft, note: String, color: ReaderAnnotation.Color,
              style: ReaderAnnotation.MarkStyle? = nil, customHex: String? = nil) throws {
        let hex = ReaderAnnotation.normalizedHex(customHex)
        let chosen = style ?? target.value.style
        if note == target.value.note && color == target.value.color && hex == target.value.customColorHex && chosen == target.value.style {
            try discard(target.id)
            return
        }
        if let saved = entries[target.id], saved.note == note, saved.color == color, saved.customColorHex == hex, saved.style == chosen, saved.target == target { return }
        let item = Entry(target: target, note: note, color: color, modified: Date(), style: chosen, customColorHex: hex)
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(item).write(to: directory.appendingPathComponent(item.id.uuidString + ".json"), options: .atomic)
        }
        entries[item.id] = item
    }

    func discard(_ id: UUID) throws {
        guard entries[id] != nil else { return }
        if let file = directory?.appendingPathComponent(id.uuidString + ".json"),
           FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
        entries[id] = nil
    }
}
