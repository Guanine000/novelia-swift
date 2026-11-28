// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import NoveliaIOSCore

final class ChapterIllustrationTests: XCTestCase {
    func testOfficialMarkerAcceptsHTTPSAndPixivRefererOnly() {
        let pixiv = ChapterIllustration.httpsURL(in: "<图片>https://i.pximg.net/img-original/img/a.png")
        XCTAssertEqual(pixiv?.host, "i.pximg.net")
        XCTAssertEqual(ChapterIllustration.referer(for: pixiv!), ChapterIllustration.pixivReferer)

        let syosetu = ChapterIllustration.httpsURL(in: "<图片>https://example.com/chapter.png")
        XCTAssertNotNil(syosetu)
        XCTAssertNil(ChapterIllustration.referer(for: syosetu!))

        XCTAssertNil(ChapterIllustration.httpsURL(in: "见 <图片>https://i.pximg.net/a.png"))
        XCTAssertNil(ChapterIllustration.httpsURL(in: "<图片>http://i.pximg.net/a.png"))
        XCTAssertNil(ChapterIllustration.referer(for: URL(string: "https://i.pximg.net:8443/a.png")!))
        XCTAssertNil(ChapterIllustration.httpsURL(in: "https://i.pximg.net/a.png"))
    }

    func testCommentEditWindowIsTwentyMinutesForTheAuthor() throws {
        let created = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(NovelCommentModeration.canModify(authorID: 7, createdAt: created, viewerUserID: 7, viewerRole: "member", now: created.addingTimeInterval(19 * 60)))
        XCTAssertFalse(NovelCommentModeration.canModify(authorID: 7, createdAt: created, viewerUserID: 7, viewerRole: "member", now: created.addingTimeInterval(20 * 60)))
        XCTAssertFalse(NovelCommentModeration.canModify(authorID: 7, createdAt: created, viewerUserID: 8, viewerRole: "member", now: created))
        XCTAssertTrue(NovelCommentModeration.canModify(authorID: 7, createdAt: created, viewerUserID: nil, viewerRole: "admin", now: created.addingTimeInterval(3600)))
        let parsed = NovelCommentModeration.createdDate(from: "2026-01-02T03:04:05Z")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: try XCTUnwrap(parsed))
        XCTAssertEqual(parts.year, 2026)
        XCTAssertEqual(parts.month, 1)
        XCTAssertEqual(parts.day, 2)
        XCTAssertEqual(parts.hour, 3)
        XCTAssertEqual(parts.minute, 4)
        XCTAssertEqual(parts.second, 5)
    }
}

final class WebNovelFileDownloadTests: XCTestCase {
    func testOfficialFilenameAndRepeatedTranslationQuery() {
        let request = WebNovelFileDownload(
            mode: .bilingual,
            translations: [.sakura, .gpt],
            translationsMode: .parallel,
            bilingualOrder: .chineseThenJapanese,
            fileType: .txt,
            filenameLanguage: .japanese
        )
        XCTAssertEqual(request.apiMode, "zh-jp")
        XCTAssertEqual(request.filename(chineseTitle: "中文名", japaneseTitle: "日本語/名"), "zh-jp.Bsg.日本語名.txt")
        let names = request.queryItems(chineseTitle: "中文名", japaneseTitle: "日本語").filter { $0.name == "translations" }.map(\.value)
        XCTAssertEqual(names, ["sakura", "gpt"])
        let chinese = WebNovelFileDownload.legacy(mode: .translated, translationSource: .youdao)
        XCTAssertEqual(chinese.filename(chineseTitle: "中文名", japaneseTitle: "日本語"), "zh.Yy.中文名.epub")
        XCTAssertEqual(chinese.translationsMode, .priority)
        let oldBilingual = WebNovelFileDownload.legacy(mode: .bilingual, translationSource: .sakura)
        XCTAssertEqual(oldBilingual.apiMode, "jp-zh")
        XCTAssertEqual(oldBilingual.translationsMode, .parallel)
    }

    func testOldDownloadRecordOmitsGeneratedOptions() throws {
        let novel = Novel(id: "remote/syosetu/n1", title: "书", author: "作者", summary: "", genres: [], chapters: [], accent: .moss, providerId: "syosetu", novelId: "n1")
        let record = DownloadedWebNovel(novel: novel, fileFilename: "old.epub", downloadedAt: Date(timeIntervalSince1970: 10),
                                        translationSource: .sakura, downloadMode: .bilingual, fileFormat: .epub)
        XCTAssertNil(record.generatedFileDownload)
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(DownloadedWebNovel.self, from: data)
        XCTAssertEqual(decoded.fileFilename, "old.epub")
        XCTAssertNil(decoded.downloadTranslations)
    }
}
