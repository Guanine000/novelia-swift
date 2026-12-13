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
