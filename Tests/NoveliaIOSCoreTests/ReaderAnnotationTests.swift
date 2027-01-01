import Foundation
import XCTest
@testable import NoveliaIOSCore

@MainActor
final class ReaderAnnotationTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ReaderAnnotationTests-\(UUID())")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func annotation(_ bookKey: String = "epub:a", start: Int = 0, quote: String = "第一段",
                            prefix: String = "", suffix: String = "", updated: TimeInterval = 10,
                            deleted: Bool? = nil) -> ReaderAnnotation {
        ReaderAnnotation(
            id: UUID(), bookKey: bookKey, chapterIndex: 0, chapterID: nil, resourceHref: "ch1.xhtml",
            progression: nil, startUTF16: start, endUTF16: start + quote.utf16.count,
            quote: quote, prefix: prefix, suffix: suffix, projectionIdentity: "",
            color: .yellow, note: "", createdAt: Date(timeIntervalSince1970: updated),
            updatedAt: Date(timeIntervalSince1970: updated), deleted: deleted
        )
    }

    func testFreeNotesStayOutOfSelectionsAndRoundTripThroughSync() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let book = try store.prepareNote(bookKey: "epub:a")
        XCTAssertThrowsError(try store.commit(book, color: .yellow, note: "  \n"))
        let whole = try store.commit(book, color: .yellow, note: "读后感")
        let draft = try store.prepareNote(bookKey: "epub:a", chapter: 0, chapterID: "abc", title: "序章")
        let section = try store.commit(draft, color: .yellow, note: "伏笔")
        let other = try store.prepareNote(bookKey: "epub:a", chapter: 0, chapterID: "abc", title: "序章")
        let last = try store.commit(other, color: .yellow, note: "第二条")
        XCTAssertTrue(store.annotations(for: "epub:a", chapter: 0).isEmpty)
        XCTAssertNil(ReaderAnnotationResolver.resolve(section, in: "正文"))
        XCTAssertFalse(ReaderAnnotation.overlaps(section, annotation()))
        XCTAssertFalse(book.value.isValidSyncRecord)
        try store.toggleFavorite(section)
        let restored = ReaderAnnotationStore(directory: directory)
        let all = restored.annotations(for: "epub:a")
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all.first, whole)
        let hits = LibraryGlobalSearch.searchAnnotations(query: "读后感", annotations: all,
                                                          bookTitlesByKey: ["epub:a": "测试"])
        XCTAssertEqual(hits.first?.noteScope, .book)
        XCTAssertEqual(hits.first?.note, whole.note)
        XCTAssertEqual(restored.annotation(id: section.id)?.chapterID, "abc")
        XCTAssertEqual(AnnotationQuery(kind: .chapter, keyword: "伏", favoritesOnly: true).results(in: all).map(\.id), [section.id])
        XCTAssertEqual(AnnotationQuery(kind: .book).results(in: all), [whole])
        XCTAssertTrue(AnnotationQuery(kind: .excerpt).results(in: all).isEmpty)
        XCTAssertTrue(AnnotationQuery(ink: "yellow").results(in: all).isEmpty)
        let text = AnnotationQuery.markdown(all, book: "测试") { _ in "第一章" }
        XCTAssertTrue(text.contains("## 整书笔记\n\n读后感"))
        XCTAssertTrue(text.contains("## 序章\n\n**章节笔记**"))
        XCTAssertFalse(text.contains("> "))
        let remote = ReaderAnnotationStore()
        try remote.applySynced(ReaderAnnotation.mergedSync([:], restored.records))
        XCTAssertEqual(remote.annotations(for: "epub:a"), all)
        try remote.removeUnchanged(last)
        try restored.applySynced(remote.records)
        XCTAssertNil(restored.annotation(id: last.id))
        XCTAssertEqual(restored.annotation(id: whole.id), whole)
    }

    func testFreeNoteDraftIdentityIsIndependentOfChapterAndSelection() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let one = try store.prepareNote(bookKey: "txt:a", chapter: 3, title: "旧章名")
        let two = try store.prepareNote(bookKey: "txt:a", chapter: 3)
        try store.drafts.save(one, note: "草稿一", color: .yellow)
        XCTAssertNil(store.drafts.matching(two))
        try store.drafts.save(two, note: "草稿二", color: .yellow)
        let next = ReaderAnnotationStore(directory: directory)
        XCTAssertEqual(next.drafts.all(for: "txt:a").count, 2)
        XCTAssertEqual(next.drafts.matching(one)?.target.value.sectionTitle, "旧章名")
        XCTAssertEqual(next.drafts.matching(two)?.note, "草稿二")
        XCTAssertTrue(next.annotations(for: "txt:a").isEmpty)
        let item = try next.commit(one, color: .yellow, note: "定稿")
        let edit = ReaderAnnotationStore.Draft(editing: item)
        let updated = try next.commit(edit, color: .yellow, note: "修订")
        XCTAssertEqual(updated.noteScope, .chapter)
        XCTAssertEqual(updated.chapterIndex, 3)
        XCTAssertThrowsError(try next.commit(edit, color: .yellow, note: "过期"))
    }

    func testBookQueryCombinesFiltersAndExportsOnlyVisibleRows() throws {
        var first = annotation(start: 0, quote: "海边\n清晨", updated: 30)
        first.note = "Blue 沙滩"
        first.favorite = true
        first.markStyle = .wavy
        first.customColorHex = "aabbcc"
        var second = annotation(start: 10, quote: "海边日记", updated: 10)
        second.note = "  \n"
        let third = annotation(start: 20, quote: "其他", updated: 20)
        let deleted = annotation(start: 30, quote: "海边已删除", deleted: true)
        let items = [first, second, third, deleted]
        var query = AnnotationQuery(keyword: " 海边 ")
        XCTAssertEqual(query.results(in: items), [first, second])
        query.order = .oldest
        XCTAssertEqual(query.results(in: items), [second, first])
        query.order = .newest
        XCTAssertEqual(query.results(in: items), [first, second])
        query.notes = .withoutNote
        XCTAssertEqual(query.results(in: items), [second])
        query.keyword = "blue"
        query.notes = .withNote
        query.ink = "#AABBCC"
        query.style = .wavy
        query.favoritesOnly = true
        let visible = query.results(in: items)
        XCTAssertEqual(visible, [first])
        let markdown = AnnotationQuery.markdown(visible, book: "测试书") { _ in "序章" }
        XCTAssertTrue(markdown.contains("## 序章\n\n> 海边\n> 清晨\n\nBlue 沙滩"))
        XCTAssertFalse(markdown.contains("日记"))
        query.ink = "yellow"
        XCTAssertTrue(query.results(in: items).isEmpty)
        query.ink = nil
        query.style = .highlight
        XCTAssertTrue(query.results(in: items).isEmpty)
    }

    func testFavoriteSurvivesDraftAndSyncWithoutChangingNoteOrPreferences() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let old = annotation()
        XCTAssertNil((try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])?["favorite"])
        try store.applySynced([old.id.uuidString: old])
        let draft = ReaderAnnotationStore.Draft(editing: old)
        try store.toggleFavorite(old)
        let reopened = ReaderAnnotationStore(directory: directory)
        let saved = try XCTUnwrap(reopened.annotation(id: old.id))
        XCTAssertTrue(saved.isFavorite)
        XCTAssertTrue(ReaderAnnotation.mergedSync([old.id.uuidString: old], reopened.records)[old.id.uuidString]?.isFavorite == true)
        XCTAssertThrowsError(try reopened.toggleFavorite(old))
        try reopened.toggleFavorite(saved)
        let unstarred = try XCTUnwrap(reopened.annotation(id: old.id))
        let resumed = try reopened.commit(draft, color: old.color, note: old.note)
        XCTAssertEqual(resumed, unstarred)
        try reopened.toggleFavorite(unstarred)
        let edited = try reopened.commit(draft, color: old.color, note: "继续写")
        XCTAssertTrue(edited.isFavorite)
        try reopened.toggleFavorite(edited)
        XCTAssertThrowsError(try reopened.commit(draft, color: old.color, note: "不能覆盖"))
        XCTAssertEqual(reopened.annotation(id: old.id)?.note, "继续写")
        XCTAssertFalse(try XCTUnwrap(reopened.annotation(id: old.id)).isFavorite)
    }

    func testAddUsesContextAndReplacesOverlaps() throws {
        let text = "第一段内容。第二段内容。"
        let store = ReaderAnnotationStore()
        let first = try store.add(bookKey: "epub:a", chapterIndex: 0, range: NSRange(location: 0, length: 3),
                                  quote: "第一段", chapterText: text, projectionIdentity: "")
        XCTAssertEqual(first.prefix, "")
        XCTAssertEqual(first.suffix, "内容。第二段内容。")

        let preview = try store.prepare(bookKey: "epub:a", chapterIndex: 0, range: NSRange(location: 1, length: 3),
                                        quote: "一段内", chapterText: text, projectionIdentity: "")
        XCTAssertEqual(preview.conflicts, [first])
        XCTAssertThrowsError(try store.commit(preview, color: .yellow, note: ""))
        XCTAssertEqual(store.annotation(id: first.id), first)
        let overlapping = try store.commit(preview, color: .yellow, note: "", replace: true)
        XCTAssertEqual(store.annotations(for: "epub:a").map(\.id), [overlapping.id])
        XCTAssertEqual(store.records[first.id.uuidString]?.isDeleted, true)

        let same = try store.add(bookKey: "epub:a", chapterIndex: 0, range: NSRange(location: 1, length: 3),
                                 quote: "一段内", chapterText: text, projectionIdentity: "",
                                 color: .green, note: "笔记")
        XCTAssertEqual(same.id, overlapping.id)
        XCTAssertEqual(store.annotations(for: "epub:a").count, 1)
        XCTAssertEqual(store.annotation(id: overlapping.id)?.color, .green)
        XCTAssertEqual(store.annotation(id: overlapping.id)?.note, "笔记")

        _ = try store.add(bookKey: "epub:a", chapterIndex: 0, range: NSRange(location: 6, length: 3),
                          quote: "第二段", chapterText: text, projectionIdentity: "")
        XCTAssertEqual(store.annotations(for: "epub:a").count, 2)
    }

    func testDuplicateHighlightAndCancelledEditLeaveNoteUnchanged() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let range = NSRange(location: 0, length: 2)
        let original = try store.add(bookKey: "txt:a", chapterIndex: 0, range: range, quote: "原文",
                                     projectionIdentity: "", color: .pink, note: "保留这条")
        let again = try store.add(bookKey: "txt:a", chapterIndex: 0, range: range, quote: "原文", projectionIdentity: "")
        XCTAssertEqual(again, original)
        let edit = try store.prepare(bookKey: "txt:a", chapterIndex: 0, range: range, quote: "原文", projectionIdentity: "")
        XCTAssertTrue(edit.editing)
        XCTAssertEqual(edit.value, original)
        let other = try store.prepare(bookKey: "txt:a", chapterIndex: 0, range: NSRange(location: 2, length: 1),
                                      quote: "旁", projectionIdentity: "")
        XCTAssertTrue(other.conflicts.isEmpty)
        XCTAssertEqual(ReaderAnnotationStore(directory: directory).annotations(for: "txt:a"), [original])
        try store.commit(edit, color: .blue, note: "")
        XCTAssertEqual(store.annotation(id: original.id)?.note, "")
    }

    func testMultipleOverlapsRequireFreshConfirmation() throws {
        let store = ReaderAnnotationStore()
        let first = try store.add(bookKey: "txt:a", chapterIndex: 1, range: NSRange(location: 0, length: 2),
                                  quote: "甲乙", projectionIdentity: "", note: "一")
        let last = try store.add(bookKey: "txt:a", chapterIndex: 1, range: NSRange(location: 3, length: 2),
                                 quote: "丁戊", projectionIdentity: "", note: "二")
        func preview() throws -> ReaderAnnotationStore.Draft {
            try store.prepare(bookKey: "txt:a", chapterIndex: 1, range: NSRange(location: 1, length: 3),
                              quote: "乙丙丁", projectionIdentity: "")
        }
        let stale = try preview()
        XCTAssertEqual(stale.conflicts, [first, last])
        try store.update(last.id, note: "同步后")
        let before = store.records
        XCTAssertThrowsError(try store.commit(stale, color: .green, note: "新", replace: true))
        XCTAssertThrowsError(try store.commit(.init(editing: last), color: .green, note: "过时"))
        XCTAssertThrowsError(try store.removeUnchanged(last))
        XCTAssertEqual(before, store.records)
        let saved = try store.commit(preview(), color: .green, note: "新", replace: true)
        XCTAssertEqual(store.annotations(for: "txt:a"), [saved])
        XCTAssertEqual(store.records.values.filter(\.isDeleted).count, 2)
        XCTAssertThrowsError(try store.commit(.init(editing: first), color: .yellow, note: "已删除"))
    }

    func testWriteFailureKeepsOldRecordsAndAllowsRetry() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let item = try store.add(bookKey: "txt:a", chapterIndex: 0, range: NSRange(location: 0, length: 2),
                                 quote: "甲乙", projectionIdentity: "", note: "原笔记")
        let draft = try store.prepare(bookKey: "txt:a", chapterIndex: 0, range: NSRange(location: 1, length: 2),
                                      quote: "乙丙", projectionIdentity: "")
        let url = directory.appendingPathComponent("annotations.json")
        let backup = directory.appendingPathComponent("old.json")
        try FileManager.default.moveItem(at: url, to: backup)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        XCTAssertThrowsError(try store.commit(draft, color: .blue, note: "新笔记", replace: true))
        XCTAssertEqual(store.annotation(id: item.id), item)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: backup, to: url)
        XCTAssertThrowsError(try store.commit(draft, color: .blue, note: String(repeating: "字", count: 4001), replace: true))
        XCTAssertEqual(ReaderAnnotationStore(directory: directory).annotations(for: "txt:a"), [item])
        let saved = try store.commit(draft, color: .blue, note: "新笔记", replace: true)
        XCTAssertEqual(ReaderAnnotationStore(directory: directory).annotations(for: "txt:a"), [saved])
    }

    func testLocalDraftSurvivesRelaunchAndMatchesOnlySameSelection() throws {
        let store = ReaderAnnotationStore(directory: directory)
        func selection(_ key: String = "txt:a", _ offset: Int = 4) throws -> ReaderAnnotationStore.Draft {
            try store.prepare(bookKey: key, chapterIndex: 2, range: NSRange(location: offset, length: 2),
                              quote: "原文", projectionIdentity: "")
        }
        let original = try selection()
        try store.drafts.save(original, note: "**笔记**", color: .pink)
        let next = ReaderAnnotationStore(directory: directory)
        XCTAssertTrue(next.records.isEmpty)
        let recovered = try XCTUnwrap(next.drafts.matching(selection()))
        XCTAssertEqual(recovered.target, original)
        XCTAssertEqual(recovered.note, "**笔记**")
        XCTAssertEqual(recovered.color, .pink)
        XCTAssertNil(next.drafts.matching(try selection("txt:b")))
        XCTAssertNil(next.drafts.matching(try selection("txt:a", 8)))
        try next.commit(recovered.target, color: recovered.color, note: recovered.note)
        try next.drafts.discard(recovered.id)
        let reopened = ReaderAnnotationStore(directory: directory)
        XCTAssertTrue(reopened.drafts.all(for: "txt:a").isEmpty)
        XCTAssertEqual(reopened.annotation(id: original.id)?.note, "**笔记**")
    }

    func testRecoveredDraftCannotOverwriteSyncedNoteOrDeletedAnnotation() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let original = try store.add(bookKey: "txt:a", chapterIndex: 1, range: NSRange(location: 0, length: 2),
                                     quote: "甲乙", projectionIdentity: "", note: "原笔记")
        try store.drafts.save(.init(editing: original), note: "本机输入", color: .blue)
        try store.update(original.id, note: "来自同步")
        let next = ReaderAnnotationStore(directory: directory)
        let current = try XCTUnwrap(next.annotation(id: original.id))
        let recovered = try XCTUnwrap(next.drafts.matching(.init(editing: current)))
        XCTAssertThrowsError(try next.commit(recovered.target, color: recovered.color, note: recovered.note))
        XCTAssertEqual(next.annotation(id: original.id)?.note, "来自同步")
        try next.remove(original.id)
        XCTAssertThrowsError(try next.commit(recovered.target, color: recovered.color, note: recovered.note))
        XCTAssertEqual(next.drafts.all(for: "txt:a").first?.note, "本机输入")
    }

    func testOversizeDraftAndRevertAreIndependentFromSavedNote() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let original = try store.add(bookKey: "txt:a", chapterIndex: 0, range: NSRange(location: 0, length: 2),
                                     quote: "甲乙", projectionIdentity: "", note: "旧")
        let target = ReaderAnnotationStore.Draft(editing: original)
        let long = String(repeating: "💡", count: 2001)
        try store.drafts.save(target, note: long, color: .green)
        XCTAssertThrowsError(try store.commit(target, color: .green, note: long))
        let next = ReaderAnnotationStore(directory: directory)
        XCTAssertEqual(next.drafts.matching(target)?.note, long)
        XCTAssertEqual(next.annotation(id: original.id), original)
        try next.drafts.save(target, note: original.note, color: original.color)
        XCTAssertNil(ReaderAnnotationStore(directory: directory).drafts.matching(target))
    }

    func testDraftWriteFailureKeepsLastSavedVersion() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let target = try store.prepare(bookKey: "txt:a", chapterIndex: 0, range: NSRange(location: 0, length: 2),
                                       quote: "甲乙", projectionIdentity: "")
        try store.drafts.save(target, note: "之前", color: .green)
        let folder = directory.appendingPathComponent("Drafts")
        try FileManager.default.moveItem(at: folder, to: directory.appendingPathComponent("backup"))
        try Data().write(to: folder)
        XCTAssertThrowsError(try store.drafts.save(target, note: "更新", color: .pink))
        XCTAssertEqual(store.drafts.matching(target)?.note, "之前")
        XCTAssertTrue(store.records.isEmpty)
    }

    func testParagraphDecorationKeepsSourceOffsetsAndIgnoresWhitespace() throws {
        let html = "<head><title>忽略</title></head><p>前😀<b>甲</b>&amp;乙</p>\n<p>　中段</p><p> </p><div>尾段<br/>未选</div>"
        let projection = BookTextSearch.AnnotationText(html: html)
        XCTAssertEqual(projection.text, BookTextSearch.plainText(html: html))
        let text = projection.text as NSString
        let selected = text.range(of: "😀甲&乙　中段尾")
        XCTAssertNotEqual(selected.location, NSNotFound)
        guard selected.location != NSNotFound else { return }
        XCTAssertEqual(projection.segments(in: selected).map(text.substring(with:)), ["😀甲&乙","中段","尾"])
        XCTAssertEqual(projection.segments(in: text.range(of: "甲&乙")), [text.range(of: "甲&乙")])
    }

    func testSegmentContextsKeepParagraphBoundaries() throws {
        let html = "<p>上一段末尾。</p><p>本段开头目标词本段结尾。</p><p>下一段开头。</p>"
        let projection = BookTextSearch.AnnotationText(html: html)
        XCTAssertEqual(projection.text, BookTextSearch.plainText(html: html))
        let text = projection.text as NSString

        let single = text.range(of: "目标词")
        XCTAssertNotEqual(single.location, NSNotFound)
        let singleContexts = projection.segmentContexts(in: single)
        XCTAssertEqual(singleContexts.count, 1)
        let singleContext = singleContexts[0]
        XCTAssertEqual(text.substring(with: singleContext.range), "目标词")
        XCTAssertEqual(text.substring(with: singleContext.paragraph), "本段开头目标词本段结尾。")
        let beforeStart = max(singleContext.paragraph.location, singleContext.range.location - 80)
        let afterEnd = min(NSMaxRange(singleContext.paragraph), NSMaxRange(singleContext.range) + 80)
        XCTAssertEqual(text.substring(with: NSRange(location: beforeStart, length: singleContext.range.location - beforeStart)), "本段开头")
        XCTAssertEqual(text.substring(with: NSRange(location: NSMaxRange(singleContext.range), length: afterEnd - NSMaxRange(singleContext.range))), "本段结尾。")

        let cross = text.range(of: "结尾。下一段")
        XCTAssertNotEqual(cross.location, NSNotFound)
        let crossContexts = projection.segmentContexts(in: cross)
        XCTAssertEqual(crossContexts.map { text.substring(with: $0.range) }, ["结尾。", "下一段"])
        XCTAssertEqual(crossContexts.map { text.substring(with: $0.paragraph) }, ["本段开头目标词本段结尾。", "下一段开头。"])
    }

    func testLocateSelectionCrossParagraphWithIndentationAndEmoji() throws {
        let html = "<p>　　第一段很长用于制造缩进与空白偏移😀。</p>\n<p>　　重复句。这是跨段起点</p><p>　　这是跨段终点。</p><p>　　重复句。</p>"
        let projection = BookTextSearch.AnnotationText(html: html)
        let text = projection.text as NSString
        // 模拟 WebKit 跨段选区：段间带换行，且末尾不带下一段缩进空白。
        let webQuote = "这是跨段起点\n\n这是跨段终点。"
        let range = try XCTUnwrap(ReaderAnnotationResolver.locateSelection(quote: webQuote, in: projection.text, near: 0.5))
        let matched = text.substring(with: range)
        XCTAssertEqual(matched, "这是跨段起点　　这是跨段终点。")
        XCTAssertFalse(matched.hasSuffix("　"))

        // 经持久化 resolver 与段内上下文拆分后仍能准确拆出两段，且不跨段。
        let saved = annotation(start: range.location, quote: matched)
        let resolved = try XCTUnwrap(ReaderAnnotationResolver.resolve(saved, in: projection.text))
        XCTAssertEqual(resolved, range)
        let contexts = projection.segmentContexts(in: resolved)
        XCTAssertEqual(contexts.map { text.substring(with: $0.range) }, ["这是跨段起点", "这是跨段终点。"])

        // 选区到达全文末尾边界时不会越界或丢失尾字符。
        let tailRange = try XCTUnwrap(ReaderAnnotationResolver.locateSelection(quote: "重复句。", in: projection.text, near: 0.98))
        XCTAssertEqual(NSMaxRange(tailRange), text.length)
        XCTAssertEqual(text.substring(with: tailRange), "重复句。")

        // 前后两处重复句按 near progression 消歧。
        let headRange = try XCTUnwrap(ReaderAnnotationResolver.locateSelection(quote: "重复句。", in: projection.text, near: 0.25))
        XCTAssertLessThan(headRange.location, tailRange.location)
    }

    func testCustomInkRoundTripDraftFavoritesAndPresetReset() throws {
        let name = "test.ink." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        let store = ReaderAnnotationStore(directory: directory, preferences: prefs)
        let draft = try store.prepare(bookKey: "txt:ink", chapterIndex: 0, range: .init(location: 0, length: 2), quote: "原文", projectionIdentity: "")
        XCTAssertNil(ReaderAnnotation.normalizedHex("00ff00;"))
        XCTAssertNil(ReaderAnnotation.normalizedHex("ＦＦ００００"))
        try store.drafts.save(draft, note: "草稿", color: .blue, style: .wavy, customHex: "#fa426a")
        let next = ReaderAnnotationStore(directory: directory, preferences: prefs)
        let saved = try XCTUnwrap(next.drafts.matching(draft))
        XCTAssertEqual(saved.customColorHex, "FA426A")
        let mark = try next.commit(draft, color: saved.color, note: saved.note, style: saved.style, customHex: saved.customColorHex)
        XCTAssertEqual(ReaderAnnotation.mergedSync([:], next.records)[mark.id.uuidString]?.customColorHex, "FA426A")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(mark)) as? [String: Any])
        XCTAssertEqual(json["color"] as? String, "blue")
        next.toggleFavorite("fa426a")
        next.toggleFavorite("#001122")
        let reopened = ReaderAnnotationStore(directory: directory, preferences: prefs)
        XCTAssertEqual(reopened.favoriteColors, ["001122", "FA426A"])
        reopened.toggleFavorite("#fa426a")
        XCTAssertEqual(reopened.favoriteColors, ["001122"])
        try reopened.update(mark.id, note: "改笔记")
        XCTAssertEqual(reopened.annotation(id: mark.id)?.customColorHex, "FA426A")
        let fresh = try reopened.prepare(bookKey: "txt:b", chapterIndex: 0, range: .init(location: 0, length: 2), quote: "新文", projectionIdentity: "")
        XCTAssertEqual(fresh.value.customColorHex, "FA426A")
        try reopened.update(mark.id, color: .pink)
        XCTAssertNil(reopened.annotation(id: mark.id)?.customColorHex)
        XCTAssertEqual(reopened.lastCustomHex, "FA426A")
    }

    func testMarkStylesRoundTripOldAndSyncedRecords() throws {
        let old = annotation()
        let data = try JSONEncoder().encode(old)
        XCTAssertNil((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["markStyle"])
        XCTAssertEqual(try JSONDecoder().decode(ReaderAnnotation.self, from: data).style, .highlight)
        let store = ReaderAnnotationStore(directory: directory)
        try store.applySynced([old.id.uuidString: old])
        var item = old
        for style in [ReaderAnnotation.MarkStyle.underline, .wavy, .noteOnly, .highlight] {
            item = try store.commit(.init(editing: item), color: .purple, note: "原笔记", style: style)
            let reopened = ReaderAnnotationStore(directory: directory)
            XCTAssertEqual(reopened.annotation(id: old.id)?.style, style)
            let merged = ReaderAnnotation.mergedSync([old.id.uuidString: old], reopened.records)
            XCTAssertEqual(merged[old.id.uuidString]?.style, style)
            XCTAssertEqual(merged[old.id.uuidString]?.note, "原笔记")
        }
    }

    func testOnlySuccessfulStyleChangesBecomeDefaults() throws {
        let name = "test.marks." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let store = ReaderAnnotationStore(directory: directory, preferences: preferences)
        func prepare(_ key: String) throws -> ReaderAnnotationStore.Draft {
            try store.prepare(bookKey: key, chapterIndex: 0, range: NSRange(location: 0, length: 2),
                              quote: "原文", projectionIdentity: "")
        }
        let old = try store.commit(prepare("txt:a"), color: .pink, note: "保留", style: .underline)
        let draft = try prepare("txt:b")
        XCTAssertEqual(draft.value.style, .underline)
        XCTAssertEqual(draft.value.color, .pink)
        XCTAssertThrowsError(try store.commit(draft, color: .green, note: "  ", style: .noteOnly))
        XCTAssertEqual(try prepare("txt:c").value.style, .underline)
        try store.commit(draft, color: .blue, note: "", style: .wavy)
        try store.update(old.id, note: "仅改笔记")
        let again = ReaderAnnotationStore(directory: directory, preferences: preferences)
        let fresh = try again.prepare(bookKey: "txt:c", chapterIndex: 1, range: NSRange(location: 1, length: 1),
                                      quote: "字", projectionIdentity: "")
        XCTAssertEqual(fresh.value.style, .wavy)
        XCTAssertEqual(fresh.value.color, .blue)
        let repeated = try prepare("txt:a")
        XCTAssertEqual(repeated.value.style, .underline)
        XCTAssertEqual(repeated.value.note, "仅改笔记")
        XCTAssertEqual(repeated.value.color, .pink)
    }

    func testDraftRemembersStyleWithoutChangingSavedNote() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let item = try store.add(bookKey: "txt:a", chapterIndex: 0, range: NSRange(location: 0, length: 2),
                                 quote: "原文", projectionIdentity: "", note: "未改")
        let draft = ReaderAnnotationStore.Draft(editing: item)
        try store.drafts.save(draft, note: item.note, color: item.color, style: .noteOnly)
        let next = ReaderAnnotationStore(directory: directory)
        XCTAssertEqual(next.drafts.matching(draft)?.style, .noteOnly)
        XCTAssertEqual(next.annotation(id: item.id), item)
        try next.drafts.save(draft, note: item.note, color: item.color, style: .highlight)
        XCTAssertNil(next.drafts.matching(draft))
    }

    func testResolverUsesContextForRepeatedQuotes() {
        let text = "重复。中间。重复。结尾。"
        let first = annotation(start: 1, quote: "重复", prefix: "", suffix: "。中间。重复。结尾。")
        let second = annotation(start: 1, quote: "重复", prefix: "重复。中间。", suffix: "。结尾。")
        XCTAssertEqual(ReaderAnnotationResolver.resolve(second, in: text)?.location, 6)
        XCTAssertEqual(ReaderAnnotationResolver.resolve(first, in: text)?.location, 0)

        let ambiguous = annotation(start: 1, quote: "重复", prefix: "", suffix: "")
        XCTAssertNil(ReaderAnnotationResolver.resolve(ambiguous, in: text))
    }

    func testResolverUsesProgressionWhenContextIsEmpty() {
        let text = "重复。中间。重复。结尾。"
        var value = annotation(start: 1, quote: "重复")
        value.progression = 0.9
        XCTAssertEqual(ReaderAnnotationResolver.resolve(value, in: text)?.location, 6)
    }

    func testMergeUsesNewerRecordAndTombstone() {
        let first = annotation(updated: 20)
        var remoteOlder = first
        remoteOlder.updatedAt = Date(timeIntervalSince1970: 10)
        var remoteDeleted = first
        remoteDeleted.deleted = true
        remoteDeleted.updatedAt = Date(timeIntervalSince1970: 30)
        XCTAssertEqual(ReaderAnnotation.merged([first.id.uuidString: first],
                                               [first.id.uuidString: remoteOlder]),
                       [first.id.uuidString: first])
        XCTAssertEqual(ReaderAnnotation.merged([first.id.uuidString: first],
                                               [first.id.uuidString: remoteDeleted])[first.id.uuidString]?.isDeleted,
                       true)
    }

    func testStorePersistsTombstoneAndRejectsInvalidRemote() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let first = try store.add(bookKey: "txt:a", chapterIndex: 1, range: NSRange(location: 0, length: 2),
                                  quote: "正文", chapterText: "正文内容", projectionIdentity: "")
        try store.remove(first.id)
        XCTAssertTrue(store.annotations(for: "txt:a").isEmpty)
        let reopened = ReaderAnnotationStore(directory: directory)
        XCTAssertEqual(reopened.records[first.id.uuidString]?.isDeleted, true)

        var invalid = annotation("book")
        invalid.note = String(repeating: "字", count: ReaderAnnotation.maxNoteLength + 1)
        try reopened.applySynced([invalid.id.uuidString: invalid])
        XCTAssertNil(reopened.records[invalid.id.uuidString])
    }

    func testSyncMergeKeepsNewerValidRecords() {
        let local = annotation(updated: 20)
        var remoteNewer = local
        remoteNewer.note = "远端笔记"
        remoteNewer.updatedAt = Date(timeIntervalSince1970: 30)
        var remoteOlder = local
        remoteOlder.note = "旧笔记"
        remoteOlder.updatedAt = Date(timeIntervalSince1970: 10)
        let merged = ReaderAnnotation.mergedSync([local.id.uuidString: local],
                                                 [local.id.uuidString: remoteNewer])
        XCTAssertEqual(merged[local.id.uuidString]?.note, "远端笔记")
        XCTAssertEqual(ReaderAnnotation.mergedSync([local.id.uuidString: local],
                                                   [local.id.uuidString: remoteOlder])[local.id.uuidString]?.note,
                       "")

        let invalid = annotation("book")
        XCTAssertTrue(ReaderAnnotation.mergedSync([:], [invalid.id.uuidString: invalid]).isEmpty)
    }

    func testValidationRejectsBadRangesAndKeys() {
        var value = annotation()
        XCTAssertTrue(value.isValid)
        value.endUTF16 = value.startUTF16
        XCTAssertFalse(value.isValid)
        value = annotation("book")
        XCTAssertFalse(value.isValid)
        value = annotation()
        value.note = String(repeating: "字", count: ReaderAnnotation.maxNoteLength + 1)
        XCTAssertFalse(value.isValid)
    }
}

extension ReaderAnnotationTests {
    func testNoteCenterFiltersSourcesAndPreservesMissingSnapshots() {
        var a = annotation("epub:a", updated: 20)
        a.favorite = true
        a.note = "回信"
        a.customColorHex = "aa1199"
        let b = annotation("epub:b", updated: 30)
        let lost = annotation("txt:missing", updated: 10)
        let items = [a, b, lost, annotation(deleted: true)]
        let titles = ["epub:a": "同一本书", "epub:b": "同一本书"]
        var query = NoteCenterQuery()
        func result() -> [UUID] {
            query.results(items, titles: titles, chapters: [a.id: "海边"], sources: ["epub:a": "文库"]).map(\.id)
        }
        XCTAssertEqual(result(), [b.id, a.id, lost.id])
        query.filter.keyword = "同一本"
        XCTAssertEqual(result(), [b.id, a.id])
        query.bookKey = "epub:b"
        XCTAssertEqual(result(), [b.id])
        query.bookKey = nil
        query.source = "文库"
        query.filter.ink = "#AA1199"
        query.filter.favoritesOnly = true
        for text in ["回信", "海边", "第一段"] {
            query.filter.keyword = text
            XCTAssertEqual(result(), [a.id])
        }
        query.filter.kind = .book
        XCTAssertTrue(result().isEmpty)
    }

    func testNoteCenterRejectsChangedBookAndMissingChapter() {
        var item = annotation("online:a")
        item.chapterID = "stable"
        let ids = ["new", "stable"]
        XCTAssertEqual(item.readingTarget(key: "online:a", legacy: nil, count: 2) { ids[$0] }?.chapterIndex, 1)
        XCTAssertNil(item.readingTarget(key: "online:b", legacy: nil, count: 2) { ids[$0] })
        XCTAssertNil(item.readingTarget(key: "online:a", legacy: nil, count: 1) { ids[$0] })
        item.noteScope = .book
        XCTAssertNil(item.readingTarget(key: "online:a", legacy: nil, count: 2) { ids[$0] })
    }

    func testLocalSourceLabelsDoNotMutateSyncedNotes() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let item = try store.commit(store.prepareNote(bookKey: "epub:first", chapter: 2, title: "第三章"),
                                    color: .blue, note: "灯塔")
        store.rememberSources([item], title: "海港") { _ in nil }
        let reopened = ReaderAnnotationStore(directory: directory)
        XCTAssertEqual(reopened.annotation(id: item.id), item)
        XCTAssertEqual(reopened.sourceLabels[item.id.uuidString]?.chapter, "第三章")
        XCTAssertEqual(reopened.sourceLabels[item.id.uuidString]?.book, "海港")
        try reopened.remove(item.id)
        XCTAssertTrue(ReaderAnnotationStore(directory: directory).sourceLabels.isEmpty)
    }
}

extension ReaderAnnotationTests {
    func testTagBatchPersistsAndRejectsStaleSelectionAtomically() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let a = annotation(), b = annotation("txt:b")
        let original = [a.id.uuidString: a, b.id.uuidString: b]
        try store.applySynced(original)
        XCTAssertNil((try JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: Any])?["tagChanges"])
        try store.organize([a, b], adding: ["  #伏笔 ", "伏笔", "回顾"], favorite: true)
        let loaded = ReaderAnnotationStore(directory: directory)
        XCTAssertEqual(loaded.records, store.records)
        let selected = Array(loaded.records.values)
        for row in selected {
            XCTAssertEqual(Set(row.tags), ["伏笔", "回顾"])
            XCTAssertTrue(row.isFavorite)
        }
        try loaded.organize(selected, removing: ["回顾"], favorite: false)
        let current = try XCTUnwrap(loaded.annotation(id: a.id))
        XCTAssertFalse(current.isFavorite)
        XCTAssertEqual(current.tags, ["伏笔"])
        let saved = loaded.records
        XCTAssertThrowsError(try loaded.organize([current, b], adding: ["人物"]))
        XCTAssertThrowsError(try loaded.organize([current], adding: ["#  "]))
        XCTAssertThrowsError(try loaded.organize([current], adding: [String(repeating: "字", count: 25)]))
        XCTAssertEqual(loaded.records, saved)
        var query = NoteCenterQuery()
        query.tag = "伏笔"
        query.filter.keyword = "#伏笔"
        XCTAssertEqual(query.results(Array(saved.values), titles: [:], chapters: [:], sources: [:]).count, 2)
        query.tag = "回顾"
        XCTAssertTrue(query.results(Array(saved.values), titles: [:], chapters: [:], sources: [:]).isEmpty)
    }

    func testTagRenameMergeRemovalKeepContentAndDraft() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let a = annotation()
        let draft = ReaderAnnotationStore.Draft(editing: a)
        try store.applySynced([a.id.uuidString: a])
        try store.organize([a], adding: ["回顾", "线索"])
        try store.renameTag("线索", to: "伏笔")
        let revised = try store.commit(draft, color: .yellow, note: "正文")
        XCTAssertEqual(Set(revised.tags), ["回顾", "伏笔"])
        XCTAssertThrowsError(try store.renameTag("回顾", to: nil, expected: [a]))
        try store.renameTag("伏笔", to: "回顾")
        XCTAssertEqual(store.annotation(id: a.id)?.tags, ["回顾"])
        try store.renameTag("回顾", to: nil)
        let updated = try XCTUnwrap(store.annotation(id: a.id))
        XCTAssertTrue(updated.tags.isEmpty)
        XCTAssertEqual(updated.note, "正文")
        XCTAssertEqual(updated.quote, a.quote)
    }

    func testOversizeTagHistoryKeepsTextAndDeletionInSync() throws {
        var note = annotation()
        let id = note.id.uuidString
        note.tagChanges = Dictionary(uniqueKeysWithValues: (0..<600).map {
            ("旧标签\($0)", ReaderAnnotation.TagChange(date: note.updatedAt, removed: true))
        })
        XCTAssertFalse(note.isValidSyncRecord)
        let outgoing = ReaderAnnotation.mergedSync([id: note], [:])
        XCTAssertEqual(outgoing[id]?.quote, note.quote)
        XCTAssertNil(outgoing[id]?.tagChanges)
        XCTAssertEqual(ReaderAnnotation.merged([id: note], outgoing)[id], note)
        note.deleted = true
        XCTAssertEqual(ReaderAnnotation.mergedSync([id: note], [:])[id]?.deleted, true)
    }

    func testTagSyncPreservesConcurrentTextAndRemovalWinsTie() throws {
        let a = annotation()
        let key = a.id.uuidString
        let original = [key: a]
        let first = ReaderAnnotationStore(), second = ReaderAnnotationStore()
        try first.applySynced(original)
        try second.applySynced(original)
        let time = Date(timeIntervalSince1970: 60)
        try first.organize([a], adding: ["线索"], now: time)
        try second.organize([a], adding: ["人物"], now: time)
        try second.update(a.id, note: "另一台设备的编辑", now: Date(timeIntervalSince1970: 40))
        let merged = ReaderAnnotation.mergedSync(first.records, second.records)
        XCTAssertEqual(merged, ReaderAnnotation.mergedSync(second.records, first.records))
        XCTAssertEqual(merged[key]?.note, "另一台设备的编辑")
        let data = try JSONEncoder().encode(merged)
        try first.applySynced(JSONDecoder().decode([String: ReaderAnnotation].self, from: data))
        XCTAssertEqual(Set(try XCTUnwrap(first.annotation(id: a.id)).tags), ["人物", "线索"])
        var deletedTag = try XCTUnwrap(merged[key])
        deletedTag.tagChanges?["线索"] = .init(date: time, removed: true)
        let removed = ReaderAnnotation.mergedSync([key: deletedTag], merged)
        XCTAssertEqual(removed[key]?.tags, ["人物"])
        XCTAssertEqual(removed, ReaderAnnotation.mergedSync(merged, [key: deletedTag]))
        var oldClient = a
        oldClient.updatedAt = Date(timeIntervalSince1970: 100)
        oldClient.note = "新正文"
        let restored = ReaderAnnotation.mergedSync(removed, [key: oldClient])
        XCTAssertEqual(restored[key]?.tags, ["人物"])
        XCTAssertEqual(restored[key]?.note, "新正文")
        oldClient.deleted = true
        XCTAssertTrue(ReaderAnnotation.mergedSync(first.records, [key: oldClient])[key]?.isDeleted == true)
    }
}

extension ReaderAnnotationTests {
    func testReviewDeckExhaustsScopeBeforeRepeating() throws {
        var deck = NoteReviewDeck()
        XCTAssertNil(deck.next(in: []))
        let ids = (0..<20).map { _ in UUID() }
        let first = try (0..<ids.count).map { _ in try XCTUnwrap(deck.next(in: ids)) }
        XCTAssertEqual(Set(first), Set(ids))
        XCTAssertNotEqual(deck.next(in: ids), first.last)
        XCTAssertEqual(deck.next(in: [ids[0]]), ids[0])
        XCTAssertNil(deck.next(in: []))
        XCTAssertNil(deck.current)
    }

    func testBatchMarkdownKeepsBookIdentityAndChapterOrder() throws {
        var excerpt = annotation("epub:a", quote: "潮汐\r\n来信")
        excerpt.chapterIndex = 4
        excerpt.tagChanges = ["伏笔": .init(date: Date(), removed: false)]
        var missing = annotation("txt:missing", quote: "原书已移除")
        missing.note = "保留的感想"
        let store = ReaderAnnotationStore()
        let book = try store.commit(store.prepareNote(bookKey: "epub:a"), color: .yellow, note: "读后感")
        let chapter = try store.commit(store.prepareNote(bookKey: "epub:a", chapter: 1, title: "第二章"), color: .blue, note: "章节笔记正文")
        let name = "../同名:书"
        let result = NoteMarkdownExport([excerpt, missing, chapter, book, annotation(quote: "已删除", deleted: true)],
            titles: [excerpt.bookKey: name, missing.bookKey: name], chapters: [excerpt.id: "第五章"])
        XCTAssertEqual(result.books.count, 2)
        XCTAssertEqual(result.count, 4)
        XCTAssertEqual(Set(result.books.map(\.filename)).count, 2)
        XCTAssertTrue(result.books.allSatisfy { !$0.filename.contains("/") && !$0.filename.contains(":") && $0.filename.hasSuffix(".md") })
        let md = result.books[0].text
        XCTAssertTrue(md.contains("## 整书笔记\n\n读后感"))
        XCTAssertTrue(md.contains("> 潮汐\n> 来信"))
        XCTAssertTrue(md.contains("#伏笔"))
        XCTAssertLessThan(try XCTUnwrap(md.range(of: "第二章")).lowerBound, try XCTUnwrap(md.range(of: "第五章")).lowerBound)
        XCTAssertTrue(result.combined.contains("保留的感想"))
        XCTAssertFalse(result.combined.contains("已删除"))
        XCTAssertFalse(result.combined.contains("epub:a"))
    }

    func testLargeNoteCenterQueryAndExport() {
        var rows: [ReaderAnnotation] = []
        var titles: [String: String] = [:]
        for i in 0..<10_000 {
            let key = "epub:book\(i % 100)"
            titles[key] = "作品 \(i % 100)"
            var note = annotation(key, quote: "海边的灯塔和一封信 \(i)", updated: Double(i))
            note.chapterIndex = i / 100
            note.favorite = i.isMultiple(of: 2)
            note.tagChanges = ["回顾": .init(date: note.createdAt, removed: false)]
            rows.append(note)
        }
        let start = ProcessInfo.processInfo.systemUptime
        var query = NoteCenterQuery()
        let all = query.results(rows, titles: titles, chapters: [:], sources: [:])
        let sorted = ProcessInfo.processInfo.systemUptime
        query.filter.favoritesOnly = true
        query.tag = "回顾"
        query.filter.keyword = "灯塔"
        let filtered = query.results(rows, titles: titles, chapters: [:], sources: [:])
        let found = ProcessInfo.processInfo.systemUptime
        let export = NoteMarkdownExport(all, titles: titles, chapters: [:])
        let bytes = export.combined.utf8.count
        let end = ProcessInfo.processInfo.systemUptime
        print("NOTE_CENTER_10K sort_ms=\(Int((sorted-start)*1000)) filter_ms=\(Int((found-sorted)*1000)) markdown_ms=\(Int((end-found)*1000)) bytes=\(bytes)")
        XCTAssertEqual(all.first?.id, rows.last?.id)
        XCTAssertEqual(filtered.count, 5_000)
        XCTAssertEqual(export.count, 10_000)
        XCTAssertEqual(export.books.count, 100)
        XCTAssertGreaterThan(bytes, 0)
    }
}

extension ReaderAnnotationTests {
    func testRecoveryRelaunchPreservesIdentityLabelsAndMetadata() throws {
        let store = ReaderAnnotationStore(directory: directory)
        var note = annotation()
        note.note = "看完最后一章再来读"
        note.favorite = true
        note.markStyle = .wavy
        note.customColorHex = "559975"
        note.tagChanges = ["伏笔": .init(date: note.createdAt, removed: false)]
        let key = note.id.uuidString
        try store.applySynced([key: note])
        store.rememberSources([note], title: "远山") { _ in "开篇" }
        try store.removeUnchanged(note)
        XCTAssertEqual(store.undoEntry?.item, note)
        XCTAssertNil(store.annotation(id: note.id))
        let marker = try XCTUnwrap(store.records[key])
        XCTAssertTrue(marker.isDeleted)
        let next = ReaderAnnotationStore(directory: directory)
        XCTAssertNil(next.undoEntry)
        let entry = try XCTUnwrap(next.recoveries[key])
        XCTAssertEqual(entry.source?.book, "远山")
        XCTAssertEqual(entry.source?.chapter, "开篇")
        try next.restore(entry, now: Date(timeIntervalSince1970: 1))
        XCTAssertTrue(next.recoveries.isEmpty)
        XCTAssertThrowsError(try next.restore(entry))
        try next.applySynced([key: marker])
        let reopened = ReaderAnnotationStore(directory: directory)
        let result = try XCTUnwrap(reopened.annotation(id: note.id))
        XCTAssertGreaterThan(result.updatedAt, marker.updatedAt)
        note.updatedAt = result.updatedAt
        XCTAssertEqual(result.generation, 2)
        note.recoveryGeneration = 2
        XCTAssertEqual(result, note)
        XCTAssertEqual(reopened.sourceLabels[key]?.book, "远山")
        XCTAssertTrue(reopened.recoveries.isEmpty)
    }

    func testRecoveryDoesNotImportHistoricalOrRemoteOnlyDeletion() throws {
        let store = ReaderAnnotationStore(directory: directory)
        var deleted = annotation()
        deleted.deleted = true
        try store.applySynced([deleted.id.uuidString: deleted])
        XCTAssertTrue(store.recoveries.isEmpty)
        XCTAssertTrue(ReaderAnnotationStore(directory: directory).recoveries.isEmpty)
        let free = try store.commit(store.prepareNote(bookKey: "txt:old"), color: .yellow, note: "感想")
        var remote = free
        remote.deleted = true
        remote.updatedAt = free.updatedAt.addingTimeInterval(10)
        let key = free.id.uuidString
        try store.applySynced([key: remote])
        XCTAssertEqual(store.recoveries[key]?.reason, .synced)
        XCTAssertNil(store.undoEntry)
        remote.deleted = nil
        remote.updatedAt = remote.updatedAt.addingTimeInterval(10)
        try store.applySynced([key: remote])
        XCTAssertTrue(store.recoveries.isEmpty)
        XCTAssertEqual(store.annotation(id: free.id), remote)
    }

    func testRecoveryConflictAndStaleUndoNeverOverwriteNewerNote() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let original = annotation()
        let key = original.id.uuidString
        try store.applySynced([key: original])
        let draft = try store.prepare(bookKey: original.bookKey, chapterIndex: 0,
            range: NSRange(location: 1, length: 2), quote: "一段", projectionIdentity: "")
        let replacement = try store.commit(draft, color: .blue, note: "新版", replace: true)
        let entry = try XCTUnwrap(store.recoveries[key])
        XCTAssertEqual(entry.reason, .replaced)
        XCTAssertThrowsError(try store.restore(entry))
        XCTAssertEqual(store.annotation(id: replacement.id), replacement)
        XCTAssertEqual(store.recoveries[key], entry)
        try store.removeUnchanged(replacement)
        try store.restore(entry)
        try store.remove(original.id)
        XCTAssertThrowsError(try store.restore(entry))
        XCTAssertTrue(store.records[key]?.isDeleted == true)
    }

    func testRecoveryFailedWritesLeaveOneAuthoritativeState() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let row = try store.commit(store.prepareNote(bookKey: "txt:a", chapter: 1), color: .yellow, note: "原文")
        let key = row.id.uuidString
        let fm = FileManager.default
        let recovery = directory.appendingPathComponent("recovery.json")
        try fm.createDirectory(at: recovery, withIntermediateDirectories: true)
        XCTAssertThrowsError(try store.removeUnchanged(row))
        XCTAssertEqual(store.annotation(id: row.id), row)
        XCTAssertTrue(store.recoveries.isEmpty)
        try fm.removeItem(at: recovery)
        let file = directory.appendingPathComponent("annotations.json")
        let backup = directory.appendingPathComponent("old.json")
        func failWrite(_ action: () throws -> Void) throws {
            try fm.moveItem(at: file, to: backup)
            try fm.createDirectory(at: file, withIntermediateDirectories: true)
            XCTAssertThrowsError(try action())
            try fm.removeItem(at: file)
            try fm.moveItem(at: backup, to: file)
        }
        try failWrite { try store.removeUnchanged(row) }
        let after = ReaderAnnotationStore(directory: directory)
        XCTAssertTrue(after.recoveries.isEmpty)
        XCTAssertEqual(after.annotation(id: row.id), row)
        try after.removeUnchanged(row)
        let entry = try XCTUnwrap(after.recoveries[key])
        try failWrite { try after.restore(entry) }
        XCTAssertEqual(ReaderAnnotationStore(directory: directory).recoveries[key], entry)
        XCTAssertNil(after.annotation(id: row.id))
        try after.restore(entry)
        XCTAssertNil(after.undoEntry)
    }
}

extension ReaderAnnotationTests {
    func testBatchUndoAndPurgeKeepSyncMarkersAndRejectChangedNotes() throws {
        let store = ReaderAnnotationStore(directory: directory)
        let a = annotation(), b = annotation("txt:b")
        try store.applySynced([a.id.uuidString: a, b.id.uuidString: b])
        var stale = b
        stale.note = "已过时"
        XCTAssertThrowsError(try store.removeSelection([a, stale], labels: [:]))
        XCTAssertEqual(store.annotation(id: a.id), a)
        try store.removeSelection([a, b], labels: [a.id: .init(book: "远山", chapter: "第一章")])
        XCTAssertEqual(store.undoEntries.count, 2)
        let first = store.undoEntries
        XCTAssertTrue(first.allSatisfy { $0.reason == .batch })
        try store.restoreSelection(first)
        XCTAssertTrue(store.recoveries.isEmpty)
        XCTAssertEqual(store.sourceLabels[a.id.uuidString]?.book, "远山")
        let active = Array(store.records.values)
        try store.removeSelection(active, labels: [:])
        XCTAssertThrowsError(try store.purge(Set(first)))
        XCTAssertEqual(store.recoveries.count, 2)
        let markers = store.records
        try store.purge(Set(store.recoveries.values))
        XCTAssertTrue(store.undoEntries.isEmpty)
        XCTAssertEqual(store.records, markers)
        let reopened = ReaderAnnotationStore(directory: directory)
        XCTAssertTrue(reopened.recoveries.isEmpty)
        try reopened.applySynced([a.id.uuidString: a, b.id.uuidString: b])
        XCTAssertEqual(reopened.records, markers)
    }

    func testMixedPlanProtectsOverlapAndRestoresChapterWithoutOverwriting() throws {
        let store = ReaderAnnotationStore(directory: directory)
        var a = annotation()
        a.note = "旧想法"
        a.favorite = true
        a.tagChanges = ["伏笔": .init(date: a.createdAt, removed: false)]
        let b = annotation("txt:b")
        try store.applySynced([a.id.uuidString: a, b.id.uuidString: b])
        try store.removeSelection([a, b], labels: [:])
        let newer = try store.add(bookKey: a.bookKey, chapterIndex: 0, range: NSRange(location: 1, length: 2),
                                  quote: "一段", projectionIdentity: "", note: "新笔记")
        let plan = try store.plan(Array(store.recoveries.values))
        XCTAssertEqual(plan.ready.map(\.id), [b.id])
        XCTAssertEqual(plan.conflicts.map(\.id), [a.id])
        try store.restoreSelection(plan.ready)
        let entry = try XCTUnwrap(plan.conflicts.first)
        XCTAssertThrowsError(try store.restoreAsChapter(entry, comparing: []))
        try store.restoreAsChapter(entry, comparing: [newer])
        let reopened = ReaderAnnotationStore(directory: directory)
        let converted = try XCTUnwrap(reopened.annotation(id: a.id))
        XCTAssertEqual(converted.noteScope, .chapter)
        XCTAssertEqual(converted.note, "「第一段」\n\n旧想法")
        XCTAssertEqual(converted.tags, ["伏笔"])
        XCTAssertTrue(converted.isFavorite && converted.isValid)
        XCTAssertEqual(reopened.annotation(id: newer.id), newer)
        XCTAssertTrue(reopened.recoveries.isEmpty)
        XCTAssertThrowsError(try reopened.restoreAsChapter(entry, comparing: [newer]))
    }

    func testMutualOverlapIsNotResolvedBySelectionOrder() throws {
        let store = ReaderAnnotationStore()
        let a = annotation(), b = annotation(start: 1)
        for row in [a, b] {
            try store.applySynced([row.id.uuidString: row])
            try store.remove(row.id)
        }
        let entries = Array(store.recoveries.values)
        XCTAssertEqual(try store.plan(entries).conflicts.count, 2)
        XCTAssertThrowsError(try store.restoreSelection(entries.reversed()))
        XCTAssertEqual(store.recoveries.count, 2)
    }

    func testRetentionChangeChecksPreviewAndDoesNotExpirePermanentSnapshots() throws {
        let suite = "NoteRetention-\(UUID().uuidString)"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let store = ReaderAnnotationStore(directory: directory, preferences: prefs)
        let a = annotation(), b = annotation("txt:b")
        let now = Date()
        try store.applySynced([a.id.uuidString: a, b.id.uuidString: b])
        try store.remove(a.id, now: now.addingTimeInterval(-28 * 86_400))
        try store.remove(b.id, now: now)
        let aged = try XCTUnwrap(store.recoveries[a.id.uuidString])
        XCTAssertEqual(store.remainingDays(aged, now: now), 2)
        XCTAssertThrowsError(try store.setRetention(7, confirming: [], now: now))
        XCTAssertEqual(store.retentionDays, 30)
        XCTAssertEqual(store.recoveries.count, 2)
        try store.setRetention(7, confirming: [aged], now: now)
        let next = ReaderAnnotationStore(directory: directory, preferences: prefs)
        XCTAssertEqual(next.retentionDays, 7)
        XCTAssertEqual(next.recoveries.count, 1)
        try next.setRetention(0, confirming: [])
        try next.cleanExpired(now: now.addingTimeInterval(1000 * 86_400))
        XCTAssertEqual(next.recoveries.count, 1)
        XCTAssertNil(next.remainingDays(aged))
        try next.setRetention(30, confirming: [])
        try next.cleanExpired(now: now.addingTimeInterval(30 * 86_400))
        XCTAssertTrue(next.recoveries.isEmpty)
        XCTAssertEqual(next.records.count, 2)
    }
}

extension ReaderAnnotationTests {
    func testRecoveryGenerationWinsOverClockSkewAndTiesConverge() throws {
        let original = annotation()
        let id = original.id.uuidString
        var deleted = original
        try deleted.transition(deleting: true, after: original, at: Date(timeIntervalSince1970: 20))
        var edited = original
        edited.updatedAt = Date(timeIntervalSince1970: 8000)
        edited.note = "慢速设备尚未收到的修改"
        let first = ReaderAnnotation.mergedSync([id: deleted], [id: edited])
        XCTAssertEqual(first, ReaderAnnotation.mergedSync([id: edited], [id: deleted]))
        XCTAssertEqual(first[id], deleted)
        var restored = original
        try restored.transition(deleting: false, after: deleted, at: Date(timeIntervalSince1970: 5))
        var tombstone = deleted
        tombstone.updatedAt = Date(timeIntervalSince1970: 9000)
        XCTAssertEqual(ReaderAnnotation.mergedSync([id: restored], [id: tombstone])[id], restored)
        var other = restored
        other.note = "另一台设备同时恢复"
        let left = ReaderAnnotation.mergedSync([id: restored], [id: other])
        let right = ReaderAnnotation.mergedSync([id: other], [id: restored])
        XCTAssertEqual(left, right)
        XCTAssertEqual(ReaderAnnotation.mergedSync(left, right), left)
        var old = original
        old.deleted = true
        XCTAssertTrue(ReaderAnnotation.merged([id: original], [id: old])[id]?.isDeleted == true)
        XCTAssertTrue(ReaderAnnotation.merged([id: old], [id: original])[id]?.isDeleted == true)
    }

    func testRecoveryBackupProtectsClearedAndRestoredSnapshots() throws {
        let a = ReaderAnnotationStore()
        let note = annotation()
        let id = note.id.uuidString
        try a.applySynced([id: note])
        try a.remove(note.id)
        let deleted = a.records
        let entries = a.recoveries
        let b = ReaderAnnotationStore(directory: directory)
        try b.applyBackup(deleted, snapshots: entries)
        let copied = ReaderAnnotationStore(directory: directory)
        XCTAssertEqual(copied.recoveries, entries)
        try copied.purge(Set(entries.values))
        try copied.applyBackup(deleted, snapshots: entries)
        try copied.applyBackup([id: note], snapshots: [:])
        XCTAssertTrue(copied.recoveries.isEmpty)
        XCTAssertNil(copied.annotation(id: note.id))
        let restored = try XCTUnwrap(entries[id])
        try a.restore(restored)
        try copied.applySynced(a.records)
        try copied.applyBackup(deleted, snapshots: entries)
        XCTAssertEqual(copied.annotation(id: note.id)?.generation, 2)
        XCTAssertTrue(copied.recoveries.isEmpty)
        let expired = ReaderAnnotationStore()
        try expired.applyBackup(deleted, snapshots: entries, now: restored.deletedAt.addingTimeInterval(31 * 86400))
        XCTAssertTrue(expired.recoveries.isEmpty)
        XCTAssertEqual(expired.records, deleted)
    }

    func testBackupDeletionProtectsCurrentLocalTextAndNoOldBackfill() throws {
        let store = ReaderAnnotationStore()
        let original = annotation()
        let key = original.id.uuidString
        var newer = original
        newer.note = "本机修改"
        newer.updatedAt = Date().addingTimeInterval(7200)
        try store.applySynced([key: newer])
        var marker = original
        try marker.transition(deleting: true, after: original, at: Date())
        try store.applyBackup([key: marker], snapshots: [:])
        XCTAssertEqual(store.recoveries[key]?.reason, .backup)
        XCTAssertEqual(store.recoveries[key]?.item, newer)
        let blank = ReaderAnnotationStore()
        try blank.applyBackup([key: marker], snapshots: [:])
        XCTAssertTrue(blank.recoveries.isEmpty)
    }
}
