// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import NoveliaIOSCore

@MainActor
final class UpdateWebNovelTests: XCTestCase {
    private func record(_ filename: String, mode: WebNovelDownloadMode? = .translated) -> DownloadedWebNovel {
        DownloadedWebNovel(novel: SyntheticBookFactory.remote("one", title: "A/B"), fileFilename: filename,
                           downloadedAt: Date(timeIntervalSince1970: 1), translationSource: .gpt,
                           downloadMode: mode, fileFormat: nil)
    }

    func testIdenticalLegacyFileOnlyCommitsConfirmedOptions() async throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let old = record("legacy.epub", mode: nil)
        XCTAssertThrowsError(try UpdateWebNovel.Request(old)) { error in
            guard case WebNovelEPUBUpdateError.configurationRequired = error else { return XCTFail("\(error)") }
        }
        let file = library.directory.appendingPathComponent(old.fileFilename)
        try Data("unchanged".utf8).write(to: file)
        let index = library.directory.appendingPathComponent("library.json")
        try JSONEncoder().encode([old]).write(to: index)
        let backend = ArchitectureFixtureBackend { file }
        let repository = LocalLibraryRepository<DownloadedWebNovel>(url: index)
        let update = UpdateWebNovel(api: backend, directory: library.directory, fileManager: .default,
            fileCopier: LocalLibraryFileCopier(), repository: repository,
            prepareEPUBUpdate: { _, _, _ in XCTFail("相同内容无需承接章节") })
        let request = try UpdateWebNovel.Request(old, configuration: .init(mode: .original, translationSource: nil))
        XCTAssertEqual(request.filename, "jp.AB.epub")
        var published: [DownloadedWebNovel] = []
        let changed = try await update.run(request, current: { old }, progress: { _ in }, publish: { published = $0 })
        XCTAssertFalse(changed)
        let saved = try XCTUnwrap(published.first)
        XCTAssertEqual(saved.downloadedAt, old.downloadedAt)
        XCTAssertEqual(saved.fileFilename, old.fileFilename)
        XCTAssertNil(saved.fileFormat)
        XCTAssertNil(saved.translationSource)
        XCTAssertEqual(saved.downloadMode, .original)
        XCTAssertEqual(try JSONDecoder().decode([DownloadedWebNovel].self, from: Data(contentsOf: index)), published)
        XCTAssertEqual(try Data(contentsOf: file), Data("unchanged".utf8))
    }

    func testReimportDuringPreparationRejectsStaleCommit() async throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let directory = library.directory
        let old = record("old.epub"), reimported = record("returned.epub")
        let index = directory.appendingPathComponent("library.json")
        let sample = directory.appendingPathComponent("new.epub")
        try Data("new".utf8).write(to: sample)
        try Data("old".utf8).write(to: directory.appendingPathComponent(old.fileFilename))
        try JSONEncoder().encode([old]).write(to: index)
        let backend = ArchitectureFixtureBackend { sample }
        let repository = LocalLibraryRepository<DownloadedWebNovel>(url: index)
        // 初次复核通过后，再用同 ID 的另一份记录替换原记录，必须在写入门闩内再次拦截。
        let update = UpdateWebNovel(api: backend, directory: directory, fileManager: .default,
            fileCopier: LocalLibraryFileCopier(), repository: repository, prepareEPUBUpdate: { _, original, _ in
                try FileManager.default.moveItem(at: original, to: directory.appendingPathComponent(reimported.fileFilename))
                try await repository.update({ $0 = [reimported] }, publish: { _ in })
            })
        do {
            _ = try await update.run(UpdateWebNovel.Request(old), current: { old }, progress: { _ in },
                                     publish: { _ in XCTFail("过期更新不能发布") })
            XCTFail("旧请求不能覆盖重新导入的书")
        } catch WebNovelEPUBUpdateError.changed {}
        XCTAssertEqual(try JSONDecoder().decode([DownloadedWebNovel].self, from: Data(contentsOf: index)), [reimported])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(),
                       ["library.json", "new.epub", "returned.epub"])
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(reimported.fileFilename)), Data("old".utf8))
    }
}

extension UpdateWebNovelTests {
    func testTXTUpdateReopensWithProgressBookmarksAndSettings() async throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let dir = library.directory
        let suite = "TXTUpdate-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ReaderSettings(defaults: defaults, bookmarks: ReaderBookmarkStore(directory: dir))
        let old = DownloadedWebNovel(novel: SyntheticBookFactory.remote("one", title: "测试"),
            fileFilename: "old.txt", downloadedAt: Date(), translationSource: nil, downloadMode: .original, fileFormat: .txt)
        let index = dir.appendingPathComponent("library.json")
        try JSONEncoder().encode([old]).write(to: index)
        let previous = "第一章 开始\n" + String(repeating: "正文一。", count: 30) + "\n第二章 重逢\n正文二，继续阅读。\n第三章 相遇\n正文三。"
        // 插入一个拆成两个分页单元的长章，并在末尾追加，目标章号和单元号不同。
        let long = String(repeating: "旧日的港口\n", count: 3000)
        let next = "第零章 序幕\n" + long + previous + "\n第四章 新章\n新的内容。"
        let sample = dir.appendingPathComponent("sample.txt")
        try Data(previous.utf8).write(to: dir.appendingPathComponent(old.fileFilename))
        try Data(next.utf8).write(to: sample)
        let oldHash = FileContentHash.sha256(Data(previous.utf8))
        let newHash = FileContentHash.sha256(Data(next.utf8))
        let key = "txt:" + oldHash
        settings.activateBook(key)
        settings.setBookPreferencesEnabled(true)
        settings.fontSize = 25
        settings.pagedTextReading = true
        let layout = Data(#"{"fontSize":25,"leftMargin":31}"#.utf8)
        defaults.set(layout, forKey: settings.styleStorageKey)
        settings.positions.recordTXT(hash: oldHash, position: .init(chapter: 1, unit: 1, offset: 6, unitCount: 3,
                                                                   tocChapterCount: 3, chapterProgression: 0.42))
        try settings.bookmarks.add(bookKey: key, chapterIndex: 1, progression: 0.42, chapterTitle: "第二章 重逢", snippet: "正文二")
        let deleted = try settings.bookmarks.add(bookKey: key, chapterIndex: 0, progression: 0, chapterTitle: "第一章 开始", snippet: "正文一")
        try settings.bookmarks.remove(deleted.id)
        let update = UpdateWebNovel(api: ArchitectureFixtureBackend { sample }, directory: dir, fileManager: .default,
            fileCopier: LocalLibraryFileCopier(), repository: LocalLibraryRepository<DownloadedWebNovel>(url: index),
            prepareEPUBUpdate: { _, _, _ in XCTFail("TXT 不进入 EPUB 校验") },
            prepareTXTUpdate: { try await settings.prepareTXTUpdate(old: $0, new: $1, rules: .defaults) })
        let changed = try await update.run(UpdateWebNovel.Request(old), current: { old }, progress: { _ in }, publish: { _ in })
        XCTAssertTrue(changed)
        let file = try XCTUnwrap(JSONDecoder().decode([DownloadedWebNovel].self, from: Data(contentsOf: index)).first)
        let reopened = ReaderSettings(defaults: defaults, bookmarks: ReaderBookmarkStore(directory: dir))
        let book = try await TXTBookCache.shared.book(at: dir.appendingPathComponent(file.fileFilename), rules: .defaults, source: .open)
        XCTAssertEqual(book.contentHash, newHash)
        reopened.activateBook("txt:" + book.contentHash)
        XCTAssertEqual(reopened.positions.txtPosition(hash: newHash), .init(chapter: 2, unit: 3, offset: 6, unitCount: 6,
                                                                           tocChapterCount: 5, chapterProgression: 0.42))
        let marks = reopened.bookmarks.bookmarks(for: "txt:" + newHash)
        XCTAssertEqual(marks.map(\.chapterIndex), [3])
        XCTAssertEqual(marks.first?.snippet, "正文二")
        XCTAssertEqual(marks.first?.chapterProgression, 0.42)
        XCTAssertEqual(reopened.fontSize, 25)
        XCTAssertTrue(reopened.pagedTextReading)
        XCTAssertEqual(defaults.data(forKey: reopened.styleStorageKey), layout)
        XCTAssertEqual(reopened.bookmarks.bookmarks(for: key).count, 1)
        XCTAssertEqual(reopened.positions.txtPosition(hash: oldHash)?.chapter, 1)
    }

    func testTXTAppendDoesNotOverwriteNewerProgressOrReviveDeletedBookmark() async throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let suite = "TXTAppend-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ReaderSettings(defaults: defaults)
        let old = library.directory.appendingPathComponent("a.txt")
        let new = library.directory.appendingPathComponent("b.txt")
        let text = "第一章 开始\n" + String(repeating: "正文一。", count: 30) + "\n第二章 重逢\n正文二。\n第三章 启程\n正文三。"
        try Data(text.utf8).write(to: old)
        try Data((text + "\n第四章 明天\n正文四。").utf8).write(to: new)
        let a = try FileContentHash.sha256(old), b = try FileContentHash.sha256(new)
        settings.positions.recordTXT(hash: a, position: .init(chapter: 1))
        try settings.bookmarks.add(bookKey: "txt:" + a, chapterIndex: 1, progression: 0, chapterTitle: "第二章 重逢", snippet: "")
        try await settings.prepareTXTUpdate(old: old, new: new, rules: .defaults)
        XCTAssertEqual(settings.positions.txtPosition(hash: b)?.chapter, 1)
        let copy = try XCTUnwrap(settings.bookmarks.bookmarks(for: "txt:" + b).first)
        try settings.bookmarks.remove(copy.id)
        settings.positions.recordTXT(hash: b, position: .init(chapter: 2))
        try await settings.prepareTXTUpdate(old: old, new: new, rules: .defaults)
        XCTAssertEqual(settings.positions.txtPosition(hash: b)?.chapter, 2)
        XCTAssertTrue(settings.bookmarks.bookmarks(for: "txt:" + b).isEmpty)
    }
}

extension UpdateWebNovelTests {
    func testTXTFullTextBecomesChaptersAndKeepsSecondChapter() async throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let suite = "TXTFullText-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ReaderSettings(defaults: defaults)
        let old = library.directory.appendingPathComponent("a.txt")
        let new = library.directory.appendingPathComponent("b.txt")
        let text = "第一章 开始\n正文一。\n第二章 重逢\n这一段是第二章的内容，应该回到这里。"
        try Data(text.utf8).write(to: old)
        try Data((text + "\n第三章 新篇\n正文三。").utf8).write(to: new)
        let a = try FileContentHash.sha256(old), b = try FileContentHash.sha256(new)
        settings.positions.recordTXT(hash: a, position: .init(chapter: 0, unit: 0, offset: 23, unitCount: 1))
        try settings.bookmarks.add(bookKey: "txt:" + a, chapterIndex: 0, progression: 0.7, chapterTitle: "全文", snippet: "第二章")
        try await settings.prepareTXTUpdate(old: old, new: new, rules: .defaults)
        let position = try XCTUnwrap(settings.positions.txtPosition(hash: b))
        XCTAssertEqual(position.chapter, 1)
        XCTAssertEqual(position.unit, 1)
        XCTAssertEqual(position.unitCount, 3)
        let mark = try XCTUnwrap(settings.bookmarks.bookmarks(for: "txt:" + b).first)
        XCTAssertEqual(mark.chapterTitle, "第二章 重逢")
        XCTAssertEqual(mark.chapterIndex, 1)
        XCTAssertGreaterThan(mark.chapterProgression, 0)
    }

    func testTXTUnmatchedBookmarkStopsReplacement() async throws {
        let library = try TemporaryLibrary()
        defer { library.cleanUp() }
        let dir = library.directory
        let suite = "TXTUnmatched-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ReaderSettings(defaults: defaults)
        let old = DownloadedWebNovel(novel: SyntheticBookFactory.remote("one", title: "测试"),
            fileFilename: "old.txt", downloadedAt: Date(), translationSource: nil, downloadMode: .original, fileFormat: .txt)
        let index = dir.appendingPathComponent("library.json")
        try JSONEncoder().encode([old]).write(to: index)
        let file = dir.appendingPathComponent(old.fileFilename)
        let sample = dir.appendingPathComponent("new.txt")
        let text = "第一章 开始\n正文一。\n第二章 重逢\n正文二。\n第三章 结束\n正文三。"
        try Data(text.utf8).write(to: file)
        try Data(text.replacingOccurrences(of: "第二章 重逢", with: "第二章 完全不同").utf8).write(to: sample)
        let a = try FileContentHash.sha256(file), b = try FileContentHash.sha256(sample)
        settings.positions.recordTXT(hash: a, position: .init(chapter: 0))
        try settings.bookmarks.add(bookKey: "txt:" + a, chapterIndex: 1, progression: 0, chapterTitle: "第二章 重逢", snippet: "")
        let update = UpdateWebNovel(api: ArchitectureFixtureBackend { sample }, directory: dir, fileManager: .default,
            fileCopier: LocalLibraryFileCopier(), repository: LocalLibraryRepository<DownloadedWebNovel>(url: index),
            prepareEPUBUpdate: { _, _, _ in XCTFail() },
            prepareTXTUpdate: { try await settings.prepareTXTUpdate(old: $0, new: $1, rules: .defaults) })
        do {
            _ = try await update.run(UpdateWebNovel.Request(old), current: { old }, progress: { _ in }, publish: { _ in XCTFail() })
            XCTFail("无法定位书签时不能替换")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("保留旧文件"))
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
        XCTAssertEqual(try JSONDecoder().decode([DownloadedWebNovel].self, from: Data(contentsOf: index)), [old])
        XCTAssertNil(settings.positions.txtPosition(hash: b))
        XCTAssertEqual(settings.bookmarks.bookmarks(for: "txt:" + a).count, 1)
    }
}
